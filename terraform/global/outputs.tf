output "ecr_registry" {
  description = "ECR registry host (for docker login / image references)."
  value       = split("/", aws_ecr_repository.this["payme/ledger-api"].repository_url)[0]
}

output "ecr_repository_urls" {
  description = "Repository URLs keyed by repository name."
  value       = { for k, r in aws_ecr_repository.this : k => r.repository_url }
}

output "ecr_ledger_api_url" {
  description = "ECR URL for payme/ledger-api."
  value       = aws_ecr_repository.this["payme/ledger-api"].repository_url
}

output "ecr_notifications_worker_url" {
  description = "ECR URL for payme/notifications-worker."
  value       = aws_ecr_repository.this["payme/notifications-worker"].repository_url
}

output "ci_role_arn" {
  description = "Role for GitHub Actions (aws-actions/configure-aws-credentials role-to-assume)."
  value       = aws_iam_role.ci.arn
}

output "github_oidc_provider_arn" {
  description = "GitHub OIDC provider ARN."
  value       = local.github_oidc_arn
}

output "terraform_plan_role_arn" {
  description = "GitHub variable AWS_TF_PLAN_ROLE_ARN."
  value       = try(aws_iam_role.tf_plan[0].arn, null)
}

output "terraform_apply_role_arn" {
  description = "GitHub variable AWS_TF_APPLY_ROLE_ARN."
  value       = try(aws_iam_role.tf_apply[0].arn, null)
}
