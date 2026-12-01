################################################################################
# Payme - dev environment.
#
# Small and cheap: single NAT gateway, 2 x t3.medium nodes, db.t4g.micro
# single-AZ, no deletion protection so the whole stack can be torn down.
################################################################################

# Explicit allow-list of AZs (by name) so the set can never silently change
# when AWS adds a zone to the region.
data "aws_availability_zones" "available" {
  state = "available"
  filter {
    name   = "zone-name"
    values = [for s in var.az_suffixes : "${var.region}${s}"]
  }
}

locals {
  name          = "payme-${var.environment}"
  cluster_name  = local.name
  app_namespace = "payme"
  azs           = data.aws_availability_zones.available.names
}

module "network" {
  source = "../../modules/network"

  name                    = local.name
  cluster_name            = local.cluster_name
  vpc_cidr                = var.vpc_cidr
  azs                     = local.azs
  single_nat_gateway      = true
  flow_log_retention_days = 30
}

module "eks" {
  source = "../../modules/eks"

  cluster_name       = local.cluster_name
  kubernetes_version = var.kubernetes_version
  vpc_id             = module.network.vpc_id
  private_subnet_ids = module.network.private_subnet_ids

  endpoint_public_access_cidrs = var.cluster_endpoint_public_access_cidrs
  cluster_admin_principal_arns = var.cluster_admin_principal_arns

  logs_kms_key_arn   = module.network.logs_kms_key_arn
  log_retention_days = 30

  deletion_protection             = false
  enable_cloudwatch_observability = var.enable_cloudwatch_observability

  node_instance_types = ["t3.medium"]
  node_min_size       = 2
  node_max_size       = 3
  node_desired_size   = 2
}

module "database" {
  source = "../../modules/database"

  identifier           = local.name
  vpc_id               = module.network.vpc_id
  db_subnet_group_name = module.network.database_subnet_group_name
  allowed_security_group_ids = [
    module.eks.node_security_group_id,
    module.eks.cluster_primary_security_group_id,
  ]

  instance_class        = "db.t4g.micro"
  multi_az              = false
  deletion_protection   = false
  backup_retention_days = 7

  # Performance Insights is not offered on every burstable micro class;
  # dev relies on CloudWatch metrics + enhanced monitoring instead.
  performance_insights_enabled = false
}

module "messaging" {
  source = "../../modules/messaging"

  name_prefix = local.name
}

module "workload_identity" {
  source = "../../modules/workload-identity"

  cluster_name  = module.eks.cluster_name
  region        = var.region
  app_namespace = local.app_namespace

  queue_arn              = module.messaging.queue_arn
  rds_master_secret_arn  = module.database.master_secret_arn
  rds_secret_kms_key_arn = module.database.kms_key_arn

  enable_cloudwatch_observability = var.enable_cloudwatch_observability
}

# ---------------------------------------------------------------------------
# Office hours: nodes to zero and RDS stopped outside 08:00-17:00, Mon-Fri.
# Saves most of the EC2 + RDS cost in non-production. Run terraform apply during
# working hours: at night the node group is at 0, below Terraform's min_size.
# ---------------------------------------------------------------------------
module "office_hours" {
  source = "../../modules/office-hours"

  name_prefix = "payme-dev"
  enabled     = var.enable_office_hours
  timezone    = var.office_hours_timezone

  cluster_name      = module.eks.cluster_name
  node_group_name   = module.eks.node_group_name
  node_group_arn    = module.eks.node_group_arn
  node_min_size     = 2
  node_max_size     = 3
  node_desired_size = 2

  db_instance_identifier = module.database.identifier
  db_instance_arn        = module.database.arn
}
