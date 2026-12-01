using System.Collections.Concurrent;
using System.Text.Json;
using Amazon.SQS;
using Amazon.SQS.Model;
using Prometheus;

namespace Payme.Notifications.Worker;

public record TransferCompleted(Guid TransferId, string Kind, Guid FromAccountId, Guid ToAccountId, long AmountMinor, string Currency, DateTime OccurredAt);

// Long-polls SQS and "sends" a notification per completed transfer.
// SQS and the outbox are at-least-once, so the same event can arrive twice: dedupe by TransferId.
// A message that keeps failing is retried by SQS and, after 5 receives, moved to the dead-letter queue.
public class SqsConsumer(IServiceProvider services, IConfiguration config, ILogger<SqsConsumer> log) : BackgroundService
{
    private static readonly Counter Sent = Metrics.CreateCounter(
        "payme_notifications_sent_total", "Notifications sent", "kind");
    private static readonly Counter Duplicates = Metrics.CreateCounter(
        "payme_notifications_duplicates_total", "Duplicate events skipped");
    private static readonly Counter Failures = Metrics.CreateCounter(
        "payme_notifications_failures_total", "Messages that failed processing (will be retried)");

    // Bounded in-memory dedupe window. In production this would live in Redis or a database table.
    private readonly ConcurrentDictionary<Guid, DateTime> _seen = new();

    public DateTime LastPollUtc { get; private set; } = DateTime.UtcNow;
    public bool Enabled { get; private set; }

    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        var queueUrl = config["Sqs:QueueUrl"];
        if (string.IsNullOrWhiteSpace(queueUrl))
        {
            log.LogWarning("Sqs:QueueUrl is not set; consumer is disabled");
            return;
        }
        Enabled = true;
        var sqs = services.GetRequiredService<IAmazonSQS>();

        while (!ct.IsCancellationRequested)
        {
            try
            {
                var response = await sqs.ReceiveMessageAsync(new ReceiveMessageRequest
                {
                    QueueUrl = queueUrl,
                    MaxNumberOfMessages = 10,
                    WaitTimeSeconds = 20, // long polling: fewer empty receives, lower cost
                }, ct);
                LastPollUtc = DateTime.UtcNow;

                foreach (var message in response.Messages ?? [])
                {
                    if (await HandleAsync(message, ct))
                        await sqs.DeleteMessageAsync(queueUrl, message.ReceiptHandle, ct);
                }
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                break;
            }
            catch (Exception e)
            {
                log.LogWarning(e, "Receive failed; retrying in 5s");
                await Task.Delay(TimeSpan.FromSeconds(5), ct);
            }
        }
    }

    private Task<bool> HandleAsync(Message message, CancellationToken ct)
    {
        try
        {
            var evt = JsonSerializer.Deserialize<TransferCompleted>(message.Body)
                      ?? throw new InvalidDataException("empty message");

            if (!_seen.TryAdd(evt.TransferId, DateTime.UtcNow))
            {
                Duplicates.Inc();
                return Task.FromResult(true); // already handled: delete it
            }
            TrimSeen();

            var naira = evt.AmountMinor / 100m;
            log.LogInformation("Notification: {Kind} of {Currency} {Amount:N2} to account {ToAccountId} (transfer {TransferId})",
                evt.Kind, evt.Currency, naira, evt.ToAccountId, evt.TransferId);
            Sent.WithLabels(evt.Kind).Inc();
            return Task.FromResult(true);
        }
        catch (Exception e)
        {
            Failures.Inc();
            log.LogError(e, "Could not process message {MessageId}; leaving it for retry", message.MessageId);
            return Task.FromResult(false); // not deleted: SQS redelivers, then dead-letters
        }
    }

    private void TrimSeen()
    {
        if (_seen.Count <= 10_000) return;
        var cutoff = DateTime.UtcNow.AddHours(-1);
        foreach (var (id, at) in _seen)
            if (at < cutoff) _seen.TryRemove(id, out _);
    }
}
