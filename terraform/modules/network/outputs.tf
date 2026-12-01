output "vpc_id" {
  description = "VPC ID."
  value       = module.vpc.vpc_id
}

output "vpc_cidr_block" {
  description = "VPC CIDR."
  value       = module.vpc.vpc_cidr_block
}

output "private_subnet_ids" {
  description = "Private (app) subnet IDs - EKS nodes and pods."
  value       = module.vpc.private_subnets
}

output "public_subnet_ids" {
  description = "Public subnet IDs - internet-facing ALBs and NAT gateways."
  value       = module.vpc.public_subnets
}

output "database_subnet_ids" {
  description = "Database subnet IDs."
  value       = module.vpc.database_subnets
}

output "database_subnet_group_name" {
  description = "RDS DB subnet group name."
  value       = module.vpc.database_subnet_group_name
}

output "nat_public_ips" {
  description = "Elastic IPs of the NAT gateways (egress IPs of the cluster)."
  value       = module.vpc.nat_public_ips
}

output "logs_kms_key_arn" {
  description = "KMS key ARN used to encrypt this environment's CloudWatch log groups."
  value       = aws_kms_key.logs.arn
}
