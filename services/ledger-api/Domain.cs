using Microsoft.EntityFrameworkCore;

namespace Payme.Ledger.Api;

// Money is always stored in minor units (kobo for NGN) as a 64-bit integer.
// Floating point never touches a balance.

public class Account
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public required string OwnerName { get; set; }
    public string Currency { get; set; } = "NGN";
    public bool IsSystem { get; set; }
    public DateTime CreatedAt { get; set; } = DateTime.UtcNow;
}

// Double-entry: every transfer writes one negative and one positive entry that sum to zero.
// A balance is never stored; it is the sum of an account's entries.
public class LedgerEntry
{
    public long Id { get; set; }
    public Guid AccountId { get; set; }
    public Guid TransferId { get; set; }
    public long AmountMinor { get; set; }
    public DateTime CreatedAt { get; set; } = DateTime.UtcNow;
}

public class Transfer
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid FromAccountId { get; set; }
    public Guid ToAccountId { get; set; }
    public long AmountMinor { get; set; }
    public string? Reference { get; set; }
    public required string Kind { get; set; } // "deposit" | "transfer"
    public required string IdempotencyKey { get; set; }
    public required string RequestHash { get; set; }
    public DateTime CreatedAt { get; set; } = DateTime.UtcNow;
}

// Transactional outbox: the event is saved in the same database transaction as the
// transfer, then published to SQS by OutboxPublisher. No transfer without its event,
// no event without its transfer.
public class OutboxMessage
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public required string Type { get; set; }
    public required string Payload { get; set; }
    public DateTime CreatedAt { get; set; } = DateTime.UtcNow;
    public DateTime? PublishedAt { get; set; }
}

public record TransferCompleted(Guid TransferId, string Kind, Guid FromAccountId, Guid ToAccountId, long AmountMinor, string Currency, DateTime OccurredAt);

public class LedgerDb(DbContextOptions<LedgerDb> options) : DbContext(options)
{
    // The settlement account funds deposits. It is the only account allowed to go negative,
    // so the sum of every entry in the ledger is always exactly zero.
    public static readonly Guid SettlementAccountId = Guid.Parse("00000000-0000-0000-0000-000000000001");

    public DbSet<Account> Accounts => Set<Account>();
    public DbSet<LedgerEntry> LedgerEntries => Set<LedgerEntry>();
    public DbSet<Transfer> Transfers => Set<Transfer>();
    public DbSet<OutboxMessage> Outbox => Set<OutboxMessage>();

    protected override void OnModelCreating(ModelBuilder b)
    {
        b.Entity<Account>().Property(a => a.OwnerName).HasMaxLength(120);
        b.Entity<Account>().Property(a => a.Currency).HasMaxLength(3);
        b.Entity<Account>().HasData(new Account
        {
            Id = SettlementAccountId,
            OwnerName = "Settlement",
            IsSystem = true,
            CreatedAt = new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc),
        });

        b.Entity<LedgerEntry>().HasIndex(e => e.AccountId);
        b.Entity<LedgerEntry>().HasIndex(e => e.TransferId);

        b.Entity<Transfer>().HasIndex(t => t.IdempotencyKey).IsUnique();
        b.Entity<Transfer>().Property(t => t.IdempotencyKey).HasMaxLength(100);
        b.Entity<Transfer>().Property(t => t.Kind).HasMaxLength(20);
        b.Entity<Transfer>().Property(t => t.Reference).HasMaxLength(140);

        b.Entity<OutboxMessage>().HasIndex(m => m.PublishedAt);
    }
}
