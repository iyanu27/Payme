################################################################################
# Payme - global stack (one per organisation, shared by every environment).
#
# In a real organisation this lives in a shared-services / tooling account:
# images are built once, pushed once, and pulled by the dev and prod accounts
# (see ecr_pull_account_ids). Here it can also run in the same account as the
# environments.
#
#   * ECR repositories for each service: immutable tags (a tag can never be
#     re-pointed at different code - important for audit and rollback),
#     scan on push, KMS encryption, keep the last N images.
#   * GitHub Actions OIDC provider + a CI role that only the main branch of
#     the Payme repo can assume, and that can only push to these two repos.
#     No long-lived AWS access keys are stored in GitHub.
################################################################################

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  repositories = toset(["payme/ledger-api", "payme/notifications-worker"])

  github_oidc_url        = "https://token.actions.githubusercontent.com"
  github_oidc_host       = "token.actions.githubusercontent.com"
  github_oidc_arn        = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
  ci_allowed_subject     = "repo:${var.github_repository}:ref:refs/heads/${var.github_branch}"
  cross_account_pullable = length(var.ecr_pull_account_ids) > 0
}

################################################################################
# ECR
################################################################################

resource "aws_ecr_repository" "this" {
  for_each = local.repositories

  name                 = each.value
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  # KMS: AWS-managed aws/ecr key by default, or a CMK if one is supplied.
  # The AWS-managed key keeps cross-account pulls working without key-policy
  # changes in the pulling accounts.
  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = var.ecr_kms_key_arn
  }
}

resource "aws_ecr_lifecycle_policy" "this" {
  for_each = aws_ecr_repository.this

  repository = each.value.name
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep only the last ${var.image_retention_count} images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = var.image_retention_count
        }
        action = { type = "expire" }
      }
    ]
  })
}

# Cross-account pull (dev/prod accounts pulling from shared-services).
# Default: no policy -> only principals in this account (with IAM permission)
# can pull. The pulling account still needs ecr:* pull permissions on its node
# role (the EKS node role has AmazonEC2ContainerRegistryReadOnly).
data "aws_iam_policy_document" "ecr_pull" {
  count = local.cross_account_pullable ? 1 : 0

  statement {
    sid = "CrossAccountPull"
    actions = [
      "ecr:BatchGetImage",
      "ecr:BatchCheckLayerAvailability",
      "ecr:GetDownloadUrlForLayer",
    ]
    principals {
      type        = "AWS"
      identifiers = [for id in var.ecr_pull_account_ids : "arn:${data.aws_partition.current.partition}:iam::${id}:root"]
    }
  }
}

resource "aws_ecr_repository_policy" "pull" {
  for_each = local.cross_account_pullable ? aws_ecr_repository.this : {}

  repository = each.value.name
  policy     = data.aws_iam_policy_document.ecr_pull[0].json
}

################################################################################
# GitHub Actions OIDC
################################################################################

# Only one provider per URL may exist per account. If another stack already
# created it, set create_github_oidc_provider = false to look it up instead.
resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 1 : 0

  url            = local.github_oidc_url
  client_id_list = ["sts.amazonaws.com"]
  # thumbprint_list omitted: IAM validates GitHub's certificate via its own
  # trusted CA library for this provider.
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 0 : 1

  url = local.github_oidc_url
}

data "aws_iam_policy_document" "ci_assume" {
  statement {
    sid     = "GitHubActionsMainBranchOnly"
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

    # Exact match (StringEquals, not StringLike): pull requests, other
    # branches, tags, forks and GitHub "environment" jobs all present a
    # different sub claim and are rejected.
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = [local.ci_allowed_subject]
    }
  }
}

resource "aws_iam_role" "ci" {
  name                 = "payme-github-ci"
  description          = "GitHub Actions (${local.ci_allowed_subject}) - push images to Payme ECR repositories"
  assume_role_policy   = data.aws_iam_policy_document.ci_assume.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "ci" {
  # GetAuthorizationToken does not support resource-level permissions.
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushPaymeImages"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      # Needed by docker/buildx to check for existing manifests/layers.
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [for r in aws_ecr_repository.this : r.arn]
  }

  dynamic "statement" {
    for_each = var.ecr_kms_key_arn == null ? [] : [var.ecr_kms_key_arn]
    content {
      sid       = "UseEcrCmk"
      actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
      resources = [statement.value]
    }
  }
}

resource "aws_iam_role_policy" "ci" {
  name   = "ecr-push"
  role   = aws_iam_role.ci.id
  policy = data.aws_iam_policy_document.ci.json
}
