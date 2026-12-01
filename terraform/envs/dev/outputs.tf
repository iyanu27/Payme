################################################################################
# Contract outputs - the Helm charts / CI on the app side depend on these
# exact names. Do not rename without updating the app side.
################################################################################

output "cluster_name" {
  description = "EKS cluster name."
  value       = module.eks.cluster_name
}

output "region" {
  description = "AWS region."
  value       = var.region
}

output "kubeconfig_command" {
  description = "Command to configure kubectl for this cluster."
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

output "vpc_id" {
  description = "VPC ID (needed by the AWS Load Balancer Controller: IMDS is not reachable from pods)."
  value       = module.network.vpc_id
}

output "rds_endpoint" {
  description = "RDS hostname only (no port)."
  value       = module.database.address
}

output "rds_port" {
  description = "RDS port."
  value       = module.database.port
}

output "rds_database_name" {
  description = "Application database name."
  value       = module.database.database_name
}

output "rds_master_secret_arn" {
  description = "Secrets Manager ARN of the RDS-managed master credentials (JSON: username, password)."
  value       = module.database.master_secret_arn
}

output "rds_master_secret_name" {
  description = "Secrets Manager name of the RDS-managed master credentials."
  value       = module.database.master_secret_name
}

output "sqs_queue_url" {
  description = "transfer-events queue URL."
  value       = module.messaging.queue_url
}

output "sqs_queue_name" {
  description = "transfer-events queue name."
  value       = module.messaging.queue_name
}

output "sqs_dlq_url" {
  description = "transfer-events DLQ URL."
  value       = module.messaging.dlq_url
}

################################################################################
# Informational extras (not part of the contract).
################################################################################

output "app_namespace" {
  description = "Namespace the Pod Identity associations expect the app in."
  value       = local.app_namespace
}

output "workload_role_arns" {
  description = "Pod Identity role ARNs per service account (associations already exist; no SA annotation needed)."
  value = {
    "payme/ledger-api"                         = module.workload_identity.ledger_api_role_arn
    "payme/notifications-worker"               = module.workload_identity.notifications_worker_role_arn
    "external-secrets/external-secrets"        = module.workload_identity.external_secrets_role_arn
    "kube-system/aws-load-balancer-controller" = module.workload_identity.aws_lb_controller_role_arn
  }
}

output "nat_public_ips" {
  description = "Cluster egress IPs."
  value       = module.network.nat_public_ips
}

output "office_hours_schedules" {
  value = module.office_hours.schedule_names
}

output "office_hours_dlq_url" {
  value = module.office_hours.dlq_url
}
