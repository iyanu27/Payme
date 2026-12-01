################################################################################
# Transfer events: ledger-api publishes, notifications-worker consumes.
#
#   payme-<env>-transfer-events      main queue
#   payme-<env>-transfer-events-dlq  poison messages after 5 failed receives
#
# Encryption: SSE-SQS (AWS-owned keys, no extra cost, no KMS permissions to
# hand out to producers/consumers). Switching to a CMK is a one-line change
# (kms_master_key_id) plus kms:GenerateDataKey/Decrypt for the two workloads.
#
# Both queues deny any request not made over TLS.
################################################################################

locals {
  queue_name = "${var.name_prefix}-transfer-events"
  dlq_name   = "${var.name_prefix}-transfer-events-dlq"
}

resource "aws_sqs_queue" "dlq" {
  name                    = local.dlq_name
  sqs_managed_sse_enabled = true

  # Keep poison messages for the maximum 14 days for investigation/replay.
  message_retention_seconds = 1209600
}

resource "aws_sqs_queue" "this" {
  name                    = local.queue_name
  sqs_managed_sse_enabled = true

  visibility_timeout_seconds = var.visibility_timeout_seconds
  message_retention_seconds  = var.message_retention_seconds
  receive_wait_time_seconds  = 20 # long polling

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })
}

# Only the main queue may use the DLQ as its dead-letter target.
resource "aws_sqs_queue_redrive_allow_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id

  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.this.arn]
  })
}

data "aws_iam_policy_document" "tls_only" {
  for_each = {
    main = aws_sqs_queue.this.arn
    dlq  = aws_sqs_queue.dlq.arn
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [each.value]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sqs_queue_policy" "main" {
  queue_url = aws_sqs_queue.this.id
  policy    = data.aws_iam_policy_document.tls_only["main"].json
}

resource "aws_sqs_queue_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id
  policy    = data.aws_iam_policy_document.tls_only["dlq"].json
}
