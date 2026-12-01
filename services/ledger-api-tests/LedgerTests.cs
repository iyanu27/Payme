using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Payme.Ledger.Api;
using Testcontainers.PostgreSql;

namespace Payme.Ledger.Api.Tests;

// One real PostgreSQL per test run (Docker required). Row locks, unique indexes and
// transactions behave exactly as in production; an in-memory fake would hide the bugs that matter.
public sealed class LedgerApiFixture : IAsyncLifetime
{
    private readonly PostgreSqlContainer _postgres = new PostgreSqlBuilder("postgres:17-alpine").Build();
    public WebApplicationFactory<Program> Factory { get; private set; } = null!;

    public async Task InitializeAsync()
    {
        await _postgres.StartAsync();
        Factory = new WebApplicationFactory<Program>().WithWebHostBuilder(b =>
        {
            b.UseSetting("ConnectionStrings:Ledger", _postgres.GetConnectionString());
            b.UseSetting("Sqs:QueueUrl", ""); // outbox rows are written; publishing is off in tests
        });
        _ = Factory.CreateClient(); // starts the app and runs migrations
    }

    public async Task DisposeAsync()
    {
        await Factory.DisposeAsync();
        await _postgres.DisposeAsync();
    }
}

public class LedgerTests(LedgerApiFixture fx) : IClassFixture<LedgerApiFixture>
{
    private readonly HttpClient _http = fx.Factory.CreateClient();

    private async Task<Guid> NewAccountAsync(long depositMinor = 0)
    {
        var created = await _http.PostAsJsonAsync("/api/accounts", new { ownerName = "Test User" });
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        var id = (await created.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("id").GetGuid();
        if (depositMinor > 0)
        {
            var deposit = await PostWithKeyAsync($"/api/accounts/{id}/deposits", new { amountMinor = depositMinor });
            Assert.Equal(HttpStatusCode.Created, deposit.StatusCode);
        }
        return id;
    }

    private Task<HttpResponseMessage> PostWithKeyAsync(string url, object body, string? key = null)
    {
        var request = new HttpRequestMessage(HttpMethod.Post, url) { Content = JsonContent.Create(body) };
        request.Headers.Add("Idempotency-Key", key ?? Guid.NewGuid().ToString());
        return _http.SendAsync(request);
    }

    private async Task<long> BalanceAsync(Guid id) =>
        (await _http.GetFromJsonAsync<JsonElement>($"/api/accounts/{id}")).GetProperty("balanceMinor").GetInt64();

    [Fact]
    public async Task Deposit_increases_balance()
    {
        var id = await NewAccountAsync(depositMinor: 50_000);
        Assert.Equal(50_000, await BalanceAsync(id));
    }

    [Fact]
    public async Task Transfer_moves_money_between_accounts()
    {
        var ada = await NewAccountAsync(10_000);
        var bayo = await NewAccountAsync();

        var res = await PostWithKeyAsync("/api/transfers", new { fromAccountId = ada, toAccountId = bayo, amountMinor = 2_500 });

        Assert.Equal(HttpStatusCode.Created, res.StatusCode);
        Assert.Equal(7_500, await BalanceAsync(ada));
        Assert.Equal(2_500, await BalanceAsync(bayo));
    }

    [Fact]
    public async Task Insufficient_funds_is_rejected_and_nothing_moves()
    {
        var ada = await NewAccountAsync(1_000);
        var bayo = await NewAccountAsync();

        var res = await PostWithKeyAsync("/api/transfers", new { fromAccountId = ada, toAccountId = bayo, amountMinor = 1_001 });

        Assert.Equal(HttpStatusCode.UnprocessableEntity, res.StatusCode);
        Assert.Equal(1_000, await BalanceAsync(ada));
        Assert.Equal(0, await BalanceAsync(bayo));
    }

    [Fact]
    public async Task Retrying_with_the_same_idempotency_key_does_not_pay_twice()
    {
        var ada = await NewAccountAsync(10_000);
        var bayo = await NewAccountAsync();
        var body = new { fromAccountId = ada, toAccountId = bayo, amountMinor = 3_000 };

        var first = await PostWithKeyAsync("/api/transfers", body, "retry-key-0001");
        var retry = await PostWithKeyAsync("/api/transfers", body, "retry-key-0001");

        Assert.Equal(HttpStatusCode.Created, first.StatusCode);
        Assert.Equal(HttpStatusCode.OK, retry.StatusCode);
        var firstId = (await first.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("id").GetGuid();
        var retryId = (await retry.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("id").GetGuid();
        Assert.Equal(firstId, retryId);
        Assert.Equal(7_000, await BalanceAsync(ada));
    }

    [Fact]
    public async Task Reusing_a_key_for_a_different_request_is_a_conflict()
    {
        var ada = await NewAccountAsync(10_000);
        var bayo = await NewAccountAsync();

        await PostWithKeyAsync("/api/transfers", new { fromAccountId = ada, toAccountId = bayo, amountMinor = 100 }, "reused-key-0001");
        var res = await PostWithKeyAsync("/api/transfers", new { fromAccountId = ada, toAccountId = bayo, amountMinor = 999 }, "reused-key-0001");

        Assert.Equal(HttpStatusCode.Conflict, res.StatusCode);
        Assert.Equal(9_900, await BalanceAsync(ada));
    }

    [Fact]
    public async Task Transfers_need_an_idempotency_key()
    {
        var res = await _http.PostAsJsonAsync("/api/transfers", new { fromAccountId = Guid.NewGuid(), toAccountId = Guid.NewGuid(), amountMinor = 1 });
        Assert.Equal(HttpStatusCode.BadRequest, res.StatusCode);
    }

    [Fact]
    public async Task Concurrent_transfers_never_overdraw_an_account()
    {
        var ada = await NewAccountAsync(10_000); // ₦100.00
        var bayo = await NewAccountAsync();

        // 25 transfers of ₦10.00 at the same time: only 10 can succeed.
        var attempts = Enumerable.Range(0, 25).Select(_ =>
            PostWithKeyAsync("/api/transfers", new { fromAccountId = ada, toAccountId = bayo, amountMinor = 1_000 }));
        var results = await Task.WhenAll(attempts);

        Assert.Equal(10, results.Count(r => r.StatusCode == HttpStatusCode.Created));
        Assert.Equal(15, results.Count(r => r.StatusCode == HttpStatusCode.UnprocessableEntity));
        Assert.Equal(0, await BalanceAsync(ada));
        Assert.Equal(10_000, await BalanceAsync(bayo));
    }

    [Fact]
    public async Task The_ledger_always_balances_and_every_transfer_has_an_event()
    {
        var ada = await NewAccountAsync(5_000);
        var bayo = await NewAccountAsync();
        await PostWithKeyAsync("/api/transfers", new { fromAccountId = ada, toAccountId = bayo, amountMinor = 1_234 });

        using var scope = fx.Factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<LedgerDb>();

        // Double-entry invariant: all entries across all accounts sum to exactly zero.
        Assert.Equal(0, await db.LedgerEntries.SumAsync(e => e.AmountMinor));
        // Transactional outbox: one event per completed transfer or deposit.
        Assert.Equal(await db.Transfers.CountAsync(), await db.Outbox.CountAsync());
    }
}
