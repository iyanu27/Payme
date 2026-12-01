# Single-account or multi-account:
#
# In a real organisation each environment lives in its own AWS account under
# AWS Organizations (dev account, prod account, shared-services account for
# the global stack), so a mistake in dev can never touch prod data and IAM
# boundaries are enforced by the account wall, not just by naming.
#
# This demo can run either way:
#   * single account: leave aws_profile / assume_role_arn unset (or set only
#     aws_profile) and every stack lands in the same account;
#   * multi-account: set assume_role_arn to a deployment role in the prod
#     account (e.g. arn:aws:iam::<prod-account-id>:role/terraform-deploy).
provider "aws" {
  region  = var.region
  profile = var.aws_profile

  dynamic "assume_role" {
    for_each = var.assume_role_arn == null ? [] : [var.assume_role_arn]
    content {
      role_arn     = assume_role.value
      session_name = "terraform-payme-${var.environment}"
    }
  }

  default_tags {
    tags = {
      Project     = "payme"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
