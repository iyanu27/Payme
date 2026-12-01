output "ledger_api_role_arn" {
  description = "IAM role for payme/ledger-api."
  value       = module.ledger_api.iam_role_arn
}

output "notifications_worker_role_arn" {
  description = "IAM role for payme/notifications-worker."
  value       = module.notifications_worker.iam_role_arn
}

output "external_secrets_role_arn" {
  description = "IAM role for external-secrets/external-secrets."
  value       = module.external_secrets.iam_role_arn
}

output "aws_lb_controller_role_arn" {
  description = "IAM role for kube-system/aws-load-balancer-controller."
  value       = module.aws_lb_controller.iam_role_arn
}

output "cloudwatch_agent_role_arn" {
  description = "IAM role for amazon-cloudwatch/cloudwatch-agent (null when disabled)."
  value       = module.cloudwatch_observability.iam_role_arn
}
