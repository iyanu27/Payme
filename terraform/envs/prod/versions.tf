terraform {
  # Pinned to the 1.9 line used locally. Upgrading to >= 1.11 lets the backend
  # switch from DynamoDB locking to S3-native locking (see backend.tf).
  required_version = ">= 1.9.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.59"
    }
  }
}
