################################################################################
# Workload identity: one IAM role per Kubernetes service account, bound with
# EKS Pod Identity associations.
#
# Why Pod Identity:
#   * No long-lived AWS keys in Kubernetes Secrets or CI.
#   * Short-lived credentials are delivered by the eks-pod-identity-agent;
#     nodes run IMDSv2 with hop limit 1, so pods cannot fall back to the
#     node role.
#   * Each role trusts pods.eks.amazonaws.com and is usable only through its
#     association (cluster + namespace + service account), so a compromised
#     pod in another namespace gets nothing.
#
# Each role carries only the actions its workload needs, scoped to specific
# resource ARNs.
################################################################################

locals {
  prefix = var.cluster_name
}

################################################################################
# payme/ledger-api: publishes transfer events.
################################################################################

module "ledger_api" {
  # checkov:skip=CKV_TF_1:Registry module pinned to an exact version; registry releases are immutable.
  # checkov:skip=CKV_AWS_109:False positive - policy documents for disabled integrations (count = 0) are evaluated by Checkov but never created.
  # checkov:skip=CKV_AWS_111:Disabled integrations (count = 0) are evaluated but never created; the LB controller policy is the upstream AWS-published one (creates/tags ELBs and SGs).
  # checkov:skip=CKV_AWS_356:False positive - disabled integrations (count = 0); the enabled LB controller policy is the upstream AWS-published policy, which needs '*' for Describe*/Create* calls.
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.11.0"

  name            = "${local.prefix}-ledger-api"
  use_name_prefix = false
  description     = "payme/ledger-api: publish to the transfer-events queue"

  attach_custom_policy      = true
  custom_policy_description = "Send messages to ${var.queue_arn}"
  policy_statements = [
    {
      sid = "PublishTransferEvents"
      actions = [
        "sqs:SendMessage",
        "sqs:GetQueueUrl",
        "sqs:GetQueueAttributes",
      ]
      resources = [var.queue_arn]
    }
  ]

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = var.app_namespace
      service_account = "ledger-api"
    }
  }

  tags = var.tags
}

################################################################################
# payme/notifications-worker: consumes transfer events.
################################################################################

module "notifications_worker" {
  # checkov:skip=CKV_TF_1:Registry module pinned to an exact version; registry releases are immutable.
  # checkov:skip=CKV_AWS_109:False positive - policy documents for disabled integrations (count = 0) are evaluated by Checkov but never created.
  # checkov:skip=CKV_AWS_111:Disabled integrations (count = 0) are evaluated but never created; the LB controller policy is the upstream AWS-published one (creates/tags ELBs and SGs).
  # checkov:skip=CKV_AWS_356:False positive - disabled integrations (count = 0); the enabled LB controller policy is the upstream AWS-published policy, which needs '*' for Describe*/Create* calls.
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.11.0"

  name            = "${local.prefix}-notifications-worker"
  use_name_prefix = false
  description     = "payme/notifications-worker: consume the transfer-events queue"

  attach_custom_policy      = true
  custom_policy_description = "Consume messages from ${var.queue_arn}"
  policy_statements = [
    {
      sid = "ConsumeTransferEvents"
      actions = [
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage",
        "sqs:ChangeMessageVisibility",
        "sqs:GetQueueUrl",
        "sqs:GetQueueAttributes",
      ]
      resources = [var.queue_arn]
    }
  ]

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = var.app_namespace
      service_account = "notifications-worker"
    }
  }

  tags = var.tags
}

################################################################################
# external-secrets/external-secrets: read the RDS master secret only.
#
# The upstream module's attach_external_secrets_policy also grants
# secretsmanager:ListSecrets/BatchGetSecretValue on "*", which is broader than
# needed, so an explicit policy is used instead.
################################################################################

module "external_secrets" {
  # checkov:skip=CKV_TF_1:Registry module pinned to an exact version; registry releases are immutable.
  # checkov:skip=CKV_AWS_109:False positive - policy documents for disabled integrations (count = 0) are evaluated by Checkov but never created.
  # checkov:skip=CKV_AWS_111:Disabled integrations (count = 0) are evaluated but never created; the LB controller policy is the upstream AWS-published one (creates/tags ELBs and SGs).
  # checkov:skip=CKV_AWS_356:False positive - disabled integrations (count = 0); the enabled LB controller policy is the upstream AWS-published policy, which needs '*' for Describe*/Create* calls.
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.11.0"

  name            = "${local.prefix}-external-secrets"
  use_name_prefix = false
  description     = "external-secrets: read the RDS master secret"

  attach_custom_policy      = true
  custom_policy_description = "Read ${var.rds_master_secret_arn}"
  policy_statements = concat(
    [
      {
        sid = "ReadRdsMasterSecret"
        actions = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret",
        ]
        resources = [var.rds_master_secret_arn]
      }
    ],
    var.rds_secret_kms_key_arn == null ? [] : [
      {
        sid       = "DecryptRdsMasterSecret"
        actions   = ["kms:Decrypt"]
        resources = [var.rds_secret_kms_key_arn]
        condition = [
          {
            test     = "StringEquals"
            variable = "kms:ViaService"
            values   = ["secretsmanager.${var.region}.amazonaws.com"]
          }
        ]
      }
    ]
  )

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "external-secrets"
      service_account = "external-secrets"
    }
  }

  tags = var.tags
}

################################################################################
# kube-system/aws-load-balancer-controller
################################################################################

module "aws_lb_controller" {
  # checkov:skip=CKV_TF_1:Registry module pinned to an exact version; registry releases are immutable.
  # checkov:skip=CKV_AWS_109:False positive - policy documents for disabled integrations (count = 0) are evaluated by Checkov but never created.
  # checkov:skip=CKV_AWS_111:Disabled integrations (count = 0) are evaluated but never created; the LB controller policy is the upstream AWS-published one (creates/tags ELBs and SGs).
  # checkov:skip=CKV_AWS_356:False positive - disabled integrations (count = 0); the enabled LB controller policy is the upstream AWS-published policy, which needs '*' for Describe*/Create* calls.
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.11.0"

  name            = "${local.prefix}-aws-lb-controller"
  use_name_prefix = false
  description     = "kube-system/aws-load-balancer-controller"

  attach_aws_lb_controller_policy = true
  aws_lb_controller_policy_name   = "${local.prefix}-aws-lb-controller"

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }

  tags = var.tags
}

################################################################################
# amazon-cloudwatch/cloudwatch-agent (only when the add-on is enabled)
################################################################################

module "cloudwatch_observability" {
  # checkov:skip=CKV_TF_1:Registry module pinned to an exact version; registry releases are immutable.
  # checkov:skip=CKV_AWS_109:False positive - policy documents for disabled integrations (count = 0) are evaluated by Checkov but never created.
  # checkov:skip=CKV_AWS_111:Disabled integrations (count = 0) are evaluated but never created; the LB controller policy is the upstream AWS-published one (creates/tags ELBs and SGs).
  # checkov:skip=CKV_AWS_356:False positive - disabled integrations (count = 0); the enabled LB controller policy is the upstream AWS-published policy, which needs '*' for Describe*/Create* calls.
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.11.0"

  create = var.enable_cloudwatch_observability

  name            = "${local.prefix}-cloudwatch-agent"
  use_name_prefix = false
  description     = "amazon-cloudwatch/cloudwatch-agent (Container Insights)"

  attach_aws_cloudwatch_observability_policy = true

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "amazon-cloudwatch"
      service_account = "cloudwatch-agent"
    }
  }

  tags = var.tags
}
