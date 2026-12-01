output "schedule_names" {
  description = "Office-hours schedules (empty when disabled)."
  value       = [for s in aws_scheduler_schedule.this : s.name]
}

output "dlq_url" {
  description = "Failed schedule runs land here."
  value       = var.enabled ? aws_sqs_queue.dlq[0].url : null
}
