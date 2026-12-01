using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using Prometheus;

namespace Payme.Ledger.Api;

public record TransferRequest(Guid FromAccountId, Guid ToAccountId, long AmountMinor, string? Reference);

public enum TransferStatus { Created, Replayed, Invalid, NotFound, InsufficientFunds, IdempotencyConflict }

public record TransferOutcome(TransferStatus Status, Transfer? Transfer = null, string? Error = null);

public class TransferService(LedgerDb db)
{
    private static readonly Counter Transfers = Metrics.CreateCounter(
        "payme_transfers_total", "Transfer and deposit attempts by kind and result", "kind", "result");
    private static readonly Counter MovedMinor = Metrics.CreateCounter(
        "payme_transfer_amount_minor_total", "Money moved, in minor units (kobo)", "kind");

    public Task<TransferOutcome> DepositAsync(Guid accountId, long amountMinor, string idempotencyKey, CancellationToken ct) =>
        MoveAsync(new TransferRequest(LedgerDb.SettlementAccountId, accountId, amountMinor, "deposit"), "deposit", idempotencyKey, ct);

    public Task<TransferOutcome> TransferAsync(TransferRequest request, string idempotencyKey, CancellationToken ct) =>
        MoveAsync(request, "transfer", idempotencyKey, ct);

    private async Task<TransferOutcome> MoveAsync(TransferRequest r, string kind, string key, CancellationToken ct)
    {
        var outcome = await MoveCoreAsync(r, kind, key, ct);
        Transfers.WithLabels(kind, outcome.Status.ToString()).Inc();
        if (outcome.Status == TransferStatus.Created) MovedMinor.WithLabels(kind).Inc(r.AmountMinor);
        return outcome;
    }

    private async Task<TransferOutcome> MoveCoreAsync(TransferRequest r, string kind, string key, CancellationToken ct)
    {
        if (r.AmountMinor <= 0) return new(TransferStatus.Invalid, Error: "amountMinor must be greater than zero");
        if (r.FromAccountId == r.ToAccountId) return new(TransferStatus.Invalid, Error: "cannot transfer to the same account");

        var hash = RequestHash(kind, r);

        // 1. Idempotency: a retried request with the same key returns the original result.
        var previous = await db.Transfers.AsNoTracking().FirstOrDefaultAsync(t => t.IdempotencyKey == key, ct);
        if (previous is not null) return Replay(previous, hash);

        await using var tx = await db.Database.BeginTransactionAsync(ct);

        // 2. Lock both accounts, always in the same order, so two opposite transfers can't deadlock
        //    and two transfers from one account can't both spend the same balance.
        var ids = new[] { r.FromAccountId, r.ToAccountId }.Order().ToArray();
        var locked = await db.Accounts
            .FromSqlInterpolated($"""SELECT * FROM "Accounts" WHERE "Id" = ANY({ids}) ORDER BY "Id" FOR UPDATE""")
            .ToListAsync(ct);
        if (locked.Count != 2) return new(TransferStatus.NotFound, Error: "account not found");

        var source = locked.Single(a => a.Id == r.FromAccountId);
        if (!source.IsSystem)
        {
            var balance = await db.LedgerEntries.Where(e => e.AccountId == r.FromAccountId).SumAsync(e => e.AmountMinor, ct);
            if (balance < r.AmountMinor) return new(TransferStatus.InsufficientFunds, Error: "insufficient funds");
        }

        // 3. Write the transfer, both ledger entries and the outbox event in one transaction.
        var transfer = new Transfer
        {
            FromAccountId = r.FromAccountId,
            ToAccountId = r.ToAccountId,
            AmountMinor = r.AmountMinor,
            Reference = r.Reference,
            Kind = kind,
            IdempotencyKey = key,
            RequestHash = hash,
        };
        db.Transfers.Add(transfer);
        db.LedgerEntries.Add(new LedgerEntry { AccountId = r.FromAccountId, TransferId = transfer.Id, AmountMinor = -r.AmountMinor });
        db.LedgerEntries.Add(new LedgerEntry { AccountId = r.ToAccountId, TransferId = transfer.Id, AmountMinor = r.AmountMinor });
        db.Outbox.Add(new OutboxMessage
        {
            Type = "transfer.completed",
            Payload = JsonSerializer.Serialize(new TransferCompleted(
                transfer.Id, kind, r.FromAccountId, r.ToAccountId, r.AmountMinor, "NGN", transfer.CreatedAt)),
        });

        try
        {
            await db.SaveChangesAsync(ct);
            await tx.CommitAsync(ct);
            return new(TransferStatus.Created, transfer);
        }
        catch (DbUpdateException e) when (e.InnerException is PostgresException { SqlState: PostgresErrorCodes.UniqueViolation })
        {
            // Two requests with the same key raced; the other one won. Return its result.
            await tx.RollbackAsync(ct);
            db.ChangeTracker.Clear();
            var winner = await db.Transfers.AsNoTracking().FirstAsync(t => t.IdempotencyKey == key, ct);
            return Replay(winner, hash);
        }
    }

    private static TransferOutcome Replay(Transfer previous, string hash) =>
        previous.RequestHash == hash
            ? new(TransferStatus.Replayed, previous)
            : new(TransferStatus.IdempotencyConflict, Error: "this Idempotency-Key was already used with a different request");

    private static string RequestHash(string kind, TransferRequest r) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(
            $"{kind}|{r.FromAccountId}|{r.ToAccountId}|{r.AmountMinor}|{r.Reference}")));
}
