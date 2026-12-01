using Amazon.SQS;
using Amazon.SQS.Model;
using Microsoft.EntityFrameworkCore;
using Prometheus;

namespace Payme.Ledger.Api;

// Publishes outbox rows to SQS. FOR UPDATE SKIP LOCKED lets every API replica run this
// loop at once without two replicas sending the same message.
// Delivery is at-least-once (a crash between send and commit re-sends), so consumers dedupe.
public class OutboxPublisher(
    IServiceScopeFactory scopes,
    IServiceProvider services,
    IConfiguration config,
    ILogger<OutboxPublisher> log) : BackgroundService
{
    private static readonly Counter Published = Metrics.CreateCounter(
        "payme_outbox_published_total", "Events published from the outbox to SQS");
    private static readonly Gauge Pending = Metrics.CreateGauge(
        "payme_outbox_pending", "Events waiting in the outbox");

    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        var queueUrl = config["Sqs:QueueUrl"];
        if (string.IsNullOrWhiteSpace(queueUrl))
        {
            log.LogWarning("Sqs:QueueUrl is not set; outbox publishing is disabled");
            return;
        }
        // Created only when publishing is on, so the API starts without AWS settings (tests, local dev).
        var sqs = services.GetRequiredService<IAmazonSQS>();

        while (!ct.IsCancellationRequested)
        {
            try
            {
                var sent = await PublishBatchAsync(sqs, queueUrl, ct);
                if (sent == 0) await Task.Delay(TimeSpan.FromSeconds(1), ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                break;
            }
            catch (Exception e)
            {
                log.LogWarning(e, "Outbox publish failed; retrying in 5s");
                await Task.Delay(TimeSpan.FromSeconds(5), ct);
            }
        }
    }

    private async Task<int> PublishBatchAsync(IAmazonSQS sqs, string queueUrl, CancellationToken ct)
    {
        using var scope = scopes.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<LedgerDb>();

        await using var tx = await db.Database.BeginTransactionAsync(ct);
        var batch = await db.Outbox
            .FromSqlRaw("""SELECT * FROM "Outbox" WHERE "PublishedAt" IS NULL ORDER BY "CreatedAt" LIMIT 20 FOR UPDATE SKIP LOCKED""")
            .ToListAsync(ct);

        foreach (var message in batch)
        {
            await sqs.SendMessageAsync(new SendMessageRequest
            {
                QueueUrl = queueUrl,
                MessageBody = message.Payload,
                MessageAttributes = new Dictionary<string, MessageAttributeValue>
                {
                    ["type"] = new() { DataType = "String", StringValue = message.Type },
                },
            }, ct);
            message.PublishedAt = DateTime.UtcNow;
        }

        await db.SaveChangesAsync(ct);
        await tx.CommitAsync(ct);
        Published.Inc(batch.Count);
        Pending.Set(await db.Outbox.CountAsync(m => m.PublishedAt == null, ct));
        return batch.Count;
    }
}
