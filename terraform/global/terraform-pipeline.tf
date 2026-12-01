# ---------------------------------------------------------------------------
# Roles for the Terraform pipeline (.github/workflows/terraform.yml).
#
#   payme-terraform-plan   read-only; assumed by pull requests and main to run `terraform plan`
#   payme-terraform-apply  can change infrastructure; assumed ONLY by jobs running in the GitHub
#                          environments global / dev / prod, where approvals are enforced
#
# Both use GitHub OIDC: no AWS keys are stored in GitHub.
# Created only when terraform_state_bucket is set, because the plan role is scoped to it.
#
# Bootstrap: this file is applied once by hand (`terraform apply` in terraform/global). From then
# on the pipeline manages everything, including these roles.
#
# Multi-account: in a real AWS Organization each workload account gets its own apply role, and
# the dev/prod GitHub environments override AWS_TF_APPLY_ROLE_ARN with that account's role.
# ---------------------------------------------------------------------------

locals {
  pipeline_enabled = var.terraform_state_bucket != "" ? 1 : 0
  repo_sub_prefix  = "repo:${var.github_repository}"
}

data "aws_iam_policy_document" "tf_plan_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Pull requests (to show a plan) and main (the pipeline re-plans before applying).
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values = [
        "${local.repo_sub_prefix}:pull_request",
        "${local.repo_sub_prefix}:ref:refs/heads/${var.github_branch}",
      ]
    }
  }
}

data "aws_iam_policy_document" "tf_apply_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Only jobs that declare one of these GitHub environments. Protection rules on the
    # environment (required reviewers, main-only) therefore gate every apply.
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values = [
        "${local.repo_sub_prefix}:environment:global",
        "${local.repo_sub_prefix}:environment:dev",
        "${local.repo_sub_prefix}:environment:prod",
      ]
    }
  }
}

# State access for plan: read state, take and release the lock. Plan never writes state.
data "aws_iam_policy_document" "tf_state_read" {
  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject", "s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.terraform_state_bucket}", "arn:aws:s3:::${var.terraform_state_bucket}/payme/*"]
  }
  statement {
    sid       = "StateLock"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:DeleteItem", "dynamodb:DescribeTable"]
    resources = ["arn:aws:dynamodb:${var.region}:${data.aws_caller_identity.current.account_id}:table/${var.terraform_lock_table}"]
  }
}

resource "aws_iam_role" "tf_plan" {
  count                = local.pipeline_enabled
  name                 = "payme-terraform-plan"
  description          = "GitHub Actions: terraform plan for Payme (read-only)"
  assume_role_policy   = data.aws_iam_policy_document.tf_plan_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "tf_plan_readonly" {
  count      = local.pipeline_enabled
  role       = aws_iam_role.tf_plan[0].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "tf_plan_state" {
  count  = local.pipeline_enabled
  name   = "terraform-state"
  role   = aws_iam_role.tf_plan[0].id
  policy = data.aws_iam_policy_document.tf_state_read.json
}

resource "aws_iam_role" "tf_apply" {
  count                = local.pipeline_enabled
  name                 = "payme-terraform-apply"
  description          = "GitHub Actions: terraform apply for Payme (environments global/dev/prod only)"
  assume_role_policy   = data.aws_iam_policy_document.tf_apply_trust.json
  max_session_duration = 7200 # creating EKS + RDS takes ~25 minutes
}

# Terraform creates IAM roles, KMS keys, VPCs, EKS and RDS, so the apply role needs broad rights.
# It is protected by WHO can assume it (environment-gated OIDC), not by narrowing WHAT it can do.
# In an organisation, attach a permissions boundary and an SCP that blocks the riskiest actions.
resource "aws_iam_role_policy_attachment" "tf_apply_admin" {
  # checkov:skip=CKV_AWS_274:Infrastructure-as-code apply role; access is gated by environment-scoped OIDC trust and GitHub approvals
  count      = local.pipeline_enabled
  role       = aws_iam_role.tf_apply[0].name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
