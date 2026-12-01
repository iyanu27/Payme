################################################################################
# Network: one VPC per environment, spread over 3 Availability Zones.
#
#   public   /24 x3  - internet-facing ALBs and NAT gateways only
#   private  /20 x3  - EKS nodes and pods (VPC CNI gives pods VPC IPs, so these
#                      are deliberately large)
#   database /24 x3  - RDS only; no route to the internet at all
#
# Keeping the database tier in its own subnets (with no NAT route) shrinks the
# blast radius: even a misconfigured security group cannot expose RDS to the
# internet, and nothing in the database tier can call out.
################################################################################

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  # 10.x.0.0/16 -> private: x.0/20, x.16/20, x.32/20
  #                public:  x.48/24, x.49/24, x.50/24
  #                database: x.56/24, x.57/24, x.58/24
  private_subnets  = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets   = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 8, 48 + i)]
  database_subnets = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 8, 56 + i)]
}

################################################################################
# KMS key for this environment's CloudWatch log groups (VPC flow logs, EKS
# control-plane logs). Logs can contain IPs, request paths and user names, so
# they are encrypted with a customer-managed key whose use is auditable in
# CloudTrail and can be revoked independently of the data itself.
################################################################################

data "aws_iam_policy_document" "logs_kms" {
  # checkov:skip=CKV_AWS_109:Key policies must reference "*" (the key itself); access is scoped by principal.
  # checkov:skip=CKV_AWS_111:Key policies must reference "*" (the key itself); access is scoped by principal.
  # checkov:skip=CKV_AWS_356:Key policies must reference "*" (the key itself); access is scoped by principal.
  statement {
    sid       = "AccountAdmin"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid = "CloudWatchLogs"
    actions = [
      "kms:Encrypt*",
      "kms:Decrypt*",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:Describe*",
    ]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.region}.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:*"]
    }
  }
}

resource "aws_kms_key" "logs" {
  description             = "${var.name} CloudWatch Logs encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.logs_kms.json
}

resource "aws_kms_alias" "logs" {
  name          = "alias/${var.name}-logs"
  target_key_id = aws_kms_key.logs.key_id
}

################################################################################
# VPC
################################################################################

module "vpc" {
  # checkov:skip=CKV_TF_1:Registry module pinned to an exact version; registry releases are immutable.
  # checkov:skip=CKV2_AWS_12:False positive - default SG is adopted with empty ingress/egress below (manage_default_security_group).
  # checkov:skip=CKV_AWS_338:Flow-log retention is a per-env variable: 30 days in dev (cost), 365 in prod.
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name = var.name
  cidr = var.vpc_cidr
  azs  = var.azs

  private_subnets  = local.private_subnets
  public_subnets   = local.public_subnets
  database_subnets = local.database_subnets

  # Database subnets get their own route table with no NAT / IGW route.
  create_database_subnet_group           = true
  create_database_subnet_route_table     = true
  create_database_internet_gateway_route = false
  create_database_nat_gateway_route      = false

  enable_dns_hostnames = true
  enable_dns_support   = true

  # dev: one shared NAT (cheap, single-AZ egress dependency)
  # prod: one NAT per AZ (an AZ outage does not take egress down for the others)
  enable_nat_gateway     = true
  single_nat_gateway     = var.single_nat_gateway
  one_nat_gateway_per_az = !var.single_nat_gateway

  # Nothing gets a public IP implicitly; ALBs/NAT get theirs explicitly.
  map_public_ip_on_launch = false

  # Adopt the default security group and strip all rules from it.
  manage_default_security_group  = true
  default_security_group_ingress = []
  default_security_group_egress  = []

  # VPC flow logs -> CloudWatch Logs (encrypted with the key above).
  enable_flow_log                                 = true
  create_flow_log_cloudwatch_log_group            = true
  create_flow_log_cloudwatch_iam_role             = true
  flow_log_traffic_type                           = "ALL"
  flow_log_max_aggregation_interval               = 60
  flow_log_cloudwatch_log_group_retention_in_days = var.flow_log_retention_days
  flow_log_cloudwatch_log_group_kms_key_id        = aws_kms_key.logs.arn
  vpc_flow_log_iam_role_name                      = "${var.name}-vpc-flow-log"
  vpc_flow_log_iam_policy_name                    = "${var.name}-vpc-flow-log"

  # Subnet discovery tags for the AWS Load Balancer Controller.
  public_subnet_tags = {
    "kubernetes.io/role/elb"                    = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"           = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }

  tags = var.tags
}
