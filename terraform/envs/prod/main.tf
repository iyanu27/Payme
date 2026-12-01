################################################################################
# Payme - prod environment.
#
# Same modules as dev, production toggles:
#   * one NAT gateway per AZ (no single-AZ egress dependency)
#   * 3 nodes spread across 3 AZs (min 3), m-class instances
#   * RDS Multi-AZ, larger instance, 30-day backups, deletion protection,
#     Performance Insights
#   * EKS deletion protection, 1-year log retention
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
  single_nat_gateway      = false
  flow_log_retention_days = 365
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
  log_retention_days = 365

  deletion_protection             = true
  enable_cloudwatch_observability = var.enable_cloudwatch_observability

  node_instance_types = ["m6i.large"]
  node_min_size       = 3
  node_max_size       = 6
  node_desired_size   = 3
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

  instance_class            = "db.t4g.medium"
  allocated_storage_gib     = 50
  max_allocated_storage_gib = 500
  multi_az                  = true
  deletion_protection       = true
  backup_retention_days     = 30

  performance_insights_enabled = true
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

  name_prefix = "payme-prod"
  enabled     = var.enable_office_hours
  timezone    = var.office_hours_timezone

  cluster_name      = module.eks.cluster_name
  node_group_name   = module.eks.node_group_name
  node_group_arn    = module.eks.node_group_arn
  node_min_size     = 3
  node_max_size     = 6
  node_desired_size = 3

  db_instance_identifier = module.database.identifier
  db_instance_arn        = module.database.arn
}
