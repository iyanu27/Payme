using System.Text.Json.Serialization;
using Amazon.SQS;
using Microsoft.EntityFrameworkCore;
using Payme.Ledger.Api;
using Prometheus;

var builder = WebApplication.CreateBuilder(args);

// The connection string comes from appsettings locally, and from a Kubernetes Secret
// (synced from AWS Secrets Manager by External Secrets Operator) on EKS.
builder.Services.AddDbContext<LedgerDb>((sp, o) =>
    o.UseNpgsql(sp.GetRequiredService<IConfiguration>().GetConnectionString("Ledger")
        ?? throw new InvalidOperationException("ConnectionStrings:Ledger is not set")));
builder.Services.AddScoped<TransferService>();

// SQS: locally an ElasticMQ endpoint; on EKS the default AWS credential chain,
// which picks up EKS Pod Identity. No access keys anywhere.
builder.Services.AddSingleton<IAmazonSQS>(sp =>
{
    var serviceUrl = sp.GetRequiredService<IConfiguration>()["Sqs:ServiceUrl"];
    return string.IsNullOrWhiteSpace(serviceUrl)
        ? new AmazonSQSClient()
        : new AmazonSQSClient(new AmazonSQSConfig { ServiceURL = serviceUrl });
});
builder.Services.AddHostedService<OutboxPublisher>();
builder.Services.ConfigureHttpJsonOptions(o => o.SerializerOptions.Converters.Add(new JsonStringEnumConverter()));

var app = builder.Build();

if (app.Configuration.GetValue("Database:MigrateOnStartup", true))
{
    using var scope = app.Services.CreateScope();
    scope.ServiceProvider.GetRequiredService<LedgerDb>().Database.Migrate(); // EF Core takes a migration lock
}

app.UseHttpMetrics();

app.MapGet("/health/live", () => Results.Ok(new { status = "alive" }));
app.MapGet("/health/ready", async (LedgerDb db) =>
    await db.Database.CanConnectAsync() ? Results.Ok(new { status = "ready" }) : Results.StatusCode(503));
app.MapMetrics();

var api = app.MapGroup("/api");

api.MapGet("/version", (IConfiguration c) => new { service = "ledger-api", version = c["App:Version"] ?? "dev" });

api.MapPost("/accounts", async (CreateAccount body, LedgerDb db) =>
{
    if (string.IsNullOrWhiteSpace(body.OwnerName) || body.OwnerName.Length > 120)
        return Results.BadRequest(new { error = "ownerName is required (max 120 characters)" });
    var account = new Account { OwnerName = body.OwnerName.Trim() };
    db.Accounts.Add(account);
    await db.SaveChangesAsync();
    return Results.Created($"/api/accounts/{account.Id}", AccountView(account, 0));
});

api.MapGet("/accounts/{id:guid}", async (Guid id, LedgerDb db) =>
{
    var account = await db.Accounts.AsNoTracking().FirstOrDefaultAsync(a => a.Id == id && !a.IsSystem);
    if (account is null) return Results.NotFound(new { error = "account not found" });
    var balance = await db.LedgerEntries.Where(e => e.AccountId == id).SumAsync(e => e.AmountMinor);
    return Results.Ok(AccountView(account, balance));
});

api.MapGet("/accounts/{id:guid}/transactions", async (Guid id, LedgerDb db) =>
    Results.Ok(await db.LedgerEntries.AsNoTracking()
        .Where(e => e.AccountId == id)
        .OrderByDescending(e => e.Id)
        .Take(50)
        .Select(e => new { e.TransferId, e.AmountMinor, direction = e.AmountMinor < 0 ? "debit" : "credit", e.CreatedAt })
        .ToListAsync()));

// Simulated funding (e.g. a bank transfer into the wallet). Comes from the settlement account.
api.MapPost("/accounts/{id:guid}/deposits", async (Guid id, Deposit body, HttpRequest http, TransferService transfers, CancellationToken ct) =>
{
    if (!TryGetIdempotencyKey(http, out var key, out var problem)) return problem!;
    return ToResult(await transfers.DepositAsync(id, body.AmountMinor, key, ct));
});

api.MapPost("/transfers", async (TransferRequest body, HttpRequest http, TransferService transfers, CancellationToken ct) =>
{
    if (!TryGetIdempotencyKey(http, out var key, out var problem)) return problem!;
    return ToResult(await transfers.TransferAsync(body, key, ct));
});

api.MapGet("/transfers/{id:guid}", async (Guid id, LedgerDb db) =>
    await db.Transfers.AsNoTracking().FirstOrDefaultAsync(t => t.Id == id) is { } t
        ? Results.Ok(TransferView(t))
        : Results.NotFound(new { error = "transfer not found" }));

app.Run();

static object AccountView(Account a, long balanceMinor) =>
    new { a.Id, a.OwnerName, a.Currency, balanceMinor, a.CreatedAt };

static object TransferView(Transfer t) =>
    new { t.Id, t.Kind, t.FromAccountId, t.ToAccountId, t.AmountMinor, t.Reference, t.CreatedAt };

static bool TryGetIdempotencyKey(HttpRequest http, out string key, out IResult? problem)
{
    key = http.Headers["Idempotency-Key"].ToString();
    problem = null;
    if (key.Length is >= 8 and <= 100) return true;
    problem = Results.BadRequest(new { error = "an Idempotency-Key header (8-100 characters) is required" });
    return false;
}

static IResult ToResult(TransferOutcome o) => o.Status switch
{
    TransferStatus.Created => Results.Created($"/api/transfers/{o.Transfer!.Id}", TransferView(o.Transfer)),
    TransferStatus.Replayed => Results.Ok(TransferView(o.Transfer!)),
    TransferStatus.NotFound => Results.NotFound(new { error = o.Error }),
    TransferStatus.InsufficientFunds => Results.UnprocessableEntity(new { error = o.Error }),
    TransferStatus.IdempotencyConflict => Results.Conflict(new { error = o.Error }),
    _ => Results.BadRequest(new { error = o.Error }),
};

public record CreateAccount(string OwnerName);
public record Deposit(long AmountMinor);

public partial class Program; // lets the test project host the API in memory
