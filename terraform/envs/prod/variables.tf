variable "environment" {
  description = "Environment name; drives resource names (payme-<environment>)."
  type        = string
  default     = "prod"
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "az_suffixes" {
  description = "The three AZ letter suffixes to use in the region (e.g. [\"a\", \"b\", \"c\"] -> us-east-1a/b/c)."
  type        = list(string)
  default     = ["a", "b", "c"]

  validation {
    condition     = length(var.az_suffixes) == 3
    error_message = "Exactly three AZs are required."
  }
}

variable "aws_profile" {
  description = "Optional named AWS CLI profile. null = default credential chain."
  type        = string
  default     = null
}

variable "assume_role_arn" {
  description = "Optional role to assume (multi-account setups: the deploy role in this environment's account)."
  type        = string
  default     = null
}

variable "vpc_cidr" {
  description = "VPC CIDR (/16). Keep dev and prod non-overlapping so they can be peered/connected later."
  type        = string
  default     = "10.20.0.0/16"
}

variable "kubernetes_version" {
  description = "EKS Kubernetes version."
  type        = string
  default     = "1.36"
}

variable "cluster_endpoint_public_access_cidrs" {
  description = "CIDRs allowed to reach the public EKS API endpoint - normally just your IP as x.x.x.x/32. Empty list = private endpoint only."
  type        = list(string)
}

variable "cluster_admin_principal_arns" {
  description = "Extra IAM principals granted cluster-admin via EKS access entries."
  type        = list(string)
  default     = []
}

variable "enable_cloudwatch_observability" {
  description = "Install the amazon-cloudwatch-observability add-on (adds CloudWatch cost)."
  type        = bool
  default     = false
}

variable "enable_office_hours" {
  description = "Scale nodes to zero and stop RDS outside working hours (see modules/office-hours)."
  type        = bool
  default     = false
}

variable "office_hours_timezone" {
  description = "IANA timezone for the 08:00 start / 17:00 stop."
  type        = string
  default     = "Africa/Lagos"
}
