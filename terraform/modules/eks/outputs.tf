output "cluster_name" {
  description = "EKS cluster name."
  value       = module.eks.cluster_name
}

output "cluster_arn" {
  description = "EKS cluster ARN."
  value       = module.eks.cluster_arn
}

output "cluster_endpoint" {
  description = "EKS API endpoint."
  value       = module.eks.cluster_endpoint
}

output "cluster_certificate_authority_data" {
  description = "Base64 cluster CA."
  value       = module.eks.cluster_certificate_authority_data
}

output "cluster_security_group_id" {
  description = "Additional cluster security group created by the module."
  value       = module.eks.cluster_security_group_id
}

output "cluster_primary_security_group_id" {
  description = "EKS-managed primary cluster security group."
  value       = module.eks.cluster_primary_security_group_id
}

output "node_security_group_id" {
  description = "Security group attached to worker nodes (and therefore to pods using node ENIs)."
  value       = module.eks.node_security_group_id
}

output "node_iam_role_arn" {
  description = "Node IAM role ARN."
  value       = module.eks.node_iam_role_arn
}

output "secrets_kms_key_arn" {
  description = "KMS key used for Kubernetes Secrets envelope encryption."
  value       = module.eks.kms_key_arn
}

output "node_group_name" {
  description = "Real name of the default managed node group (random suffix included)."
  value       = split(":", module.eks.eks_managed_node_groups["default"].node_group_id)[1]
}

output "node_group_arn" {
  value = module.eks.eks_managed_node_groups["default"].node_group_arn
}
