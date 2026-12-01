variable "cluster_name" {
  description = "EKS cluster name, e.g. payme-dev."
  type        = string
}

variable "kubernetes_version" {
  description = "Kubernetes minor version for the control plane and node group."
  type        = string
  default     = "1.36"
}

variable "vpc_id" {
  description = "VPC ID."
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs (one per AZ) for control-plane ENIs and nodes."
  type        = list(string)
}

variable "endpoint_public_access_cidrs" {
  description = <<-EOT
    CIDRs allowed to reach the public EKS API endpoint (e.g. ["203.0.113.10/32"] = your IP).
    An empty list disables the public endpoint entirely (private-only; reach it via VPN/SSM/bastion).
    0.0.0.0/0 is rejected on purpose.
  EOT
  type        = list(string)

  validation {
    condition     = !contains(var.endpoint_public_access_cidrs, "0.0.0.0/0")
    error_message = "Refusing to expose the EKS API to 0.0.0.0/0. Pass your own IP/32 or an office/VPN range."
  }
}

variable "enable_cluster_creator_admin_permissions" {
  description = "Grant the identity running Terraform cluster-admin through an access entry."
  type        = bool
  default     = true
}

variable "cluster_admin_principal_arns" {
  description = "Additional IAM role/user ARNs that get AmazonEKSClusterAdminPolicy via access entries (e.g. an SSO admin role)."
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  description = "Retention for EKS control-plane logs."
  type        = number
  default     = 365
}

variable "logs_kms_key_arn" {
  description = "KMS key ARN for encrypting the control-plane CloudWatch log group."
  type        = string
}

variable "deletion_protection" {
  description = "Enable EKS cluster deletion protection."
  type        = bool
  default     = false
}

variable "enable_cloudwatch_observability" {
  description = "Install the amazon-cloudwatch-observability add-on (Container Insights). Its Pod Identity role is created by the workload-identity module."
  type        = bool
  default     = false
}

variable "node_instance_types" {
  description = "Instance types for the managed node group."
  type        = list(string)
  default     = ["t3.medium"]
}

variable "node_min_size" {
  description = "Minimum node count."
  type        = number
}

variable "node_max_size" {
  description = "Maximum node count."
  type        = number
}

variable "node_desired_size" {
  description = "Desired node count at creation (later changes are usually made by an autoscaler)."
  type        = number
}

variable "node_disk_size_gib" {
  description = "Root EBS volume size for nodes."
  type        = number
  default     = 50
}

variable "tags" {
  description = "Extra tags."
  type        = map(string)
  default     = {}
}
