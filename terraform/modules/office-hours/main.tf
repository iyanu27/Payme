# Office-hours schedule: scale the EKS nodes to zero and stop RDS outside working hours.
#
# EventBridge Scheduler calls the EKS and RDS APIs directly ("universal targets"), so there is
# no Lambda function to build, patch or monitor. Failed invocations are retried, then sent to a
# dead-letter queue, so a broken schedule is visible instead of silently costing money.
#
# What keeps running overnight (and still costs money): the EKS control plane, NAT gateway(s),
# the ALB and storage. What stops: worker nodes (EC2) and the database instance.
# RDS restarts any stopped instance automatically after 7 days, well beyond a weekend.

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  count = var.enabled ? 1 : 0
}

resource "aws_scheduler_schedule_group" "this" {
  count = local.count
  name  = "${var.name_prefix}-office-hours"
}

# Failed schedule runs land here (inspect with: aws sqs receive-message --queue-url ...).
resource "aws_sqs_queue" "dlq" {
  count                     = local.count
  name                      = "${var.name_prefix}-office-hours-dlq"
  message_retention_seconds = 1209600 # 14 days
  sqs_managed_sse_enabled   = true
}

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    # Only schedules in this account may use the role (confused-deputy protection).
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  count              = local.count
  name               = "${var.name_prefix}-office-hours"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}

# Least privilege: resize this one node group, start/stop this one database, write to the DLQ.
data "aws_iam_policy_document" "permissions" {
  count = local.count

  statement {
    sid       = "ResizeNodeGroup"
    actions   = ["eks:UpdateNodegroupConfig", "eks:DescribeNodegroup"]
    resources = [var.node_group_arn]
  }

  statement {
    sid       = "StartStopDatabase"
    actions   = ["rds:StartDBInstance", "rds:StopDBInstance", "rds:DescribeDBInstances"]
    resources = [var.db_instance_arn]
  }

  statement {
    sid       = "DeadLetter"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.dlq[0].arn]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  count  = local.count
  name   = "office-hours"
  role   = aws_iam_role.scheduler[0].id
  policy = data.aws_iam_policy_document.permissions[0].json
}

locals {
  # Universal-target input uses the SDK member names in PascalCase.
  nodes_down = jsonencode({
    ClusterName   = var.cluster_name
    NodegroupName = var.node_group_name
    ScalingConfig = { MinSize = 0, DesiredSize = 0, MaxSize = var.node_max_size }
  })
  nodes_up = jsonencode({
    ClusterName   = var.cluster_name
    NodegroupName = var.node_group_name
    ScalingConfig = { MinSize = var.node_min_size, DesiredSize = var.node_desired_size, MaxSize = var.node_max_size }
  })
  db = jsonencode({ DbInstanceIdentifier = var.db_instance_identifier })

  schedules = var.enabled ? {
    "db-start"    = { cron = var.db_start_cron, api = "rds:startDBInstance", input = local.db }
    "nodes-start" = { cron = var.nodes_start_cron, api = "eks:updateNodegroupConfig", input = local.nodes_up }
    "nodes-stop"  = { cron = var.nodes_stop_cron, api = "eks:updateNodegroupConfig", input = local.nodes_down }
    "db-stop"     = { cron = var.db_stop_cron, api = "rds:stopDBInstance", input = local.db }
  } : {}
}

resource "aws_scheduler_schedule" "this" {
  # checkov:skip=CKV_AWS_297:Inputs hold only resource names (cluster, node group, DB id); AWS-owned key is sufficient
  for_each   = local.schedules
  name       = "${var.name_prefix}-${each.key}"
  group_name = aws_scheduler_schedule_group.this[0].name

  schedule_expression          = each.value.cron
  schedule_expression_timezone = var.timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:${data.aws_partition.current.partition}:scheduler:::aws-sdk:${each.value.api}"
    role_arn = aws_iam_role.scheduler[0].arn
    input    = each.value.input

    retry_policy {
      maximum_retry_attempts       = 3
      maximum_event_age_in_seconds = 3600
    }

    dead_letter_config {
      arn = aws_sqs_queue.dlq[0].arn
    }
  }
}
