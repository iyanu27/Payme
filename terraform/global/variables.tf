variable "region" {
  description = "AWS region for ECR."
  type        = string
  default     = "us-east-1"
}

variable "aws_profile" {
  description = "Optional named AWS CLI profile. null = default credential chain."
  type        = string
  default     = null
}

variable "assume_role_arn" {
  description = "Optional role to assume (multi-account: the deploy role in the shared-services account)."
  type        = string
  default     = null
}

variable "github_repository" {
  description = "GitHub owner/repo allowed to assume the CI role."
  type        = string
  default     = "iyanu27/Payme"
}

variable "github_branch" {
  description = "Only workflows running on this branch may assume the CI role."
  type        = string
  default     = "main"
}

variable "create_github_oidc_provider" {
  description = "Create the GitHub OIDC provider. Set false if the account already has one for token.actions.githubusercontent.com."
  type        = bool
  default     = true
}

variable "ecr_pull_account_ids" {
  description = "Other AWS account IDs (e.g. dev and prod accounts) allowed to pull images. Empty = same account only."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for id in var.ecr_pull_account_ids : can(regex("^[0-9]{12}$", id))])
    error_message = "Each entry must be a 12-digit AWS account ID."
  }
}

variable "ecr_kms_key_arn" {
  description = "Optional CMK for ECR encryption. null = AWS-managed aws/ecr key."
  type        = string
  default     = null
}

variable "image_retention_count" {
  description = "Number of images kept per repository."
  type        = number
  default     = 30
}

variable "terraform_state_bucket" {
  description = "Name of the S3 bucket holding Terraform state. Setting it creates the plan/apply roles for the Terraform pipeline."
  type        = string
  default     = ""
}

variable "terraform_lock_table" {
  description = "DynamoDB table used for Terraform state locking."
  type        = string
  default     = "payme-tf-locks"
}
