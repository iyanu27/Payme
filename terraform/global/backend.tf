# Partial S3 backend configuration. Supply the rest at init time:
#
#   terraform init \
#     -backend-config="bucket=<state-bucket>" \
#     -backend-config="region=<region>" \
#     -backend-config="dynamodb_table=<lock-table>"
#
# Locking: S3-native locking (use_lockfile = true) needs Terraform >= 1.10
# (GA in 1.11). This repo targets Terraform 1.9, which rejects use_lockfile,
# so locking uses a DynamoDB table instead. Because lock settings are passed
# via -backend-config, moving to S3-native locking after a Terraform upgrade
# is a command-line change only:
#     -backend-config="use_lockfile=true"   (and drop dynamodb_table)
terraform {
  backend "s3" {
    key     = "payme/global/terraform.tfstate"
    encrypt = true
  }
}
