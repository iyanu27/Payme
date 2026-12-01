variable "cluster_name" {
  description = "EKS cluster name (also used as the IAM role name prefix)."
  type        = string
}

variable "region" {
  description = "AWS region (used for the kms:ViaService condition)."
  type        = string
}

variable "app_namespace" {
  description = "Kubernetes namespace of the Payme application workloads."
  type        = string
  default     = "payme"
}

variable "queue_arn" {
  description = "ARN of the transfer-events queue."
  type        = string
}

variable "rds_master_secret_arn" {
  description = "ARN of the RDS-managed master secret."
  type        = string
}

variable "rds_secret_kms_key_arn" {
  description = "CMK encrypting the RDS master secret (null if the AWS-managed key is used)."
  type        = string
  default     = null
}

variable "enable_cloudwatch_observability" {
  description = "Create the Pod Identity role for the amazon-cloudwatch-observability add-on."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Extra tags."
  type        = map(string)
  default     = {}
}
