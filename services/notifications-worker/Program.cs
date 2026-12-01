using Amazon.SQS;
using Payme.Notifications.Worker;
using Prometheus;

var builder = WebApplication.CreateBuilder(args);

// Locally: ElasticMQ endpoint. On EKS: default credential chain → EKS Pod Identity.
builder.Services.AddSingleton<IAmazonSQS>(sp =>
{
    var serviceUrl = sp.GetRequiredService<IConfiguration>()["Sqs:ServiceUrl"];
    return string.IsNullOrWhiteSpace(serviceUrl)
        ? new AmazonSQSClient()
        : new AmazonSQSClient(new AmazonSQSConfig { ServiceURL = serviceUrl });
});
builder.Services.AddSingleton<SqsConsumer>();
builder.Services.AddHostedService(sp => sp.GetRequiredService<SqsConsumer>());

var app = builder.Build();
app.UseHttpMetrics();

app.MapGet("/health/live", (SqsConsumer consumer) =>
    // Unhealthy if the receive loop has been stuck for longer than two long-poll cycles.
    !consumer.Enabled || DateTime.UtcNow - consumer.LastPollUtc < TimeSpan.FromMinutes(2)
        ? Results.Ok(new { status = "alive" })
        : Results.StatusCode(503));
app.MapGet("/health/ready", () => Results.Ok(new { status = "ready" }));
app.MapMetrics();

app.Run();
