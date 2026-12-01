################################################################################
# EKS cluster + managed node group.
#
# Security posture:
#   * authentication_mode = API: cluster access is granted only through EKS
#     access entries (IAM-native, auditable in CloudTrail), never via the
#     legacy aws-auth ConfigMap.
#   * Kubernetes Secrets are envelope-encrypted with a dedicated KMS CMK.
#   * All control-plane log types are shipped to an encrypted log group.
#   * API endpoint: private access always on (nodes talk to it inside the VPC);
#     public access restricted to an explicit CIDR allow-list.
#   * Nodes: private subnets only, IMDSv2 required with hop limit 1 (pods
#     cannot steal the node role), encrypted gp3 root volumes.
#   * Workload AWS access uses EKS Pod Identity (see workload-identity module),
#     so IRSA's OIDC provider is not created.
################################################################################

locals {
  addons_base = {
    # Networking must exist before nodes join, otherwise nodes stay NotReady.
    vpc-cni = {
      before_compute = true
      # Turns on the VPC CNI network policy agent so Kubernetes NetworkPolicy
      # objects are enforced (default-deny per namespace is set by the app's
      # Helm charts).
      configuration_values = jsonencode({
        enableNetworkPolicy = "true"
      })
    }
    eks-pod-identity-agent = {
      before_compute = true
    }
    kube-proxy = {}
    coredns    = {}
  }

  addons_observability = var.enable_cloudwatch_observability ? {
    amazon-cloudwatch-observability = {}
  } : {}

  admin_access_entries = {
    for idx, arn in var.cluster_admin_principal_arns : "admin-${idx}" => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }
}

data "aws_partition" "current" {}

module "eks" {
  # checkov:skip=CKV_TF_1:Registry module pinned to an exact version; registry releases are immutable.
  # checkov:skip=CKV_AWS_37:False positive - all five log types are passed via enabled_log_types below; Checkov cannot resolve the module variable.
  # checkov:skip=CKV_AWS_58:False positive - encryption_config for secrets with a module-created CMK is set below.
  # checkov:skip=CKV2_AWS_5:False positive - cluster/node SGs are attached to the EKS cluster and launch template inside the module; self-managed SG has count 0.
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version

  vpc_id                   = var.vpc_id
  subnet_ids               = var.private_subnet_ids
  control_plane_subnet_ids = var.private_subnet_ids

  # API endpoint
  endpoint_private_access      = true
  endpoint_public_access       = length(var.endpoint_public_access_cidrs) > 0
  endpoint_public_access_cidrs = var.endpoint_public_access_cidrs

  # Access: IAM access entries only.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = var.enable_cluster_creator_admin_permissions
  access_entries                           = local.admin_access_entries

  # Secrets envelope encryption with a module-managed CMK (rotation on).
  create_kms_key          = true
  enable_kms_key_rotation = true
  encryption_config = {
    resources = ["secrets"]
  }

  # Control-plane logging.
  enabled_log_types                      = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
  cloudwatch_log_group_retention_in_days = var.log_retention_days
  cloudwatch_log_group_kms_key_id        = var.logs_kms_key_arn

  deletion_protection = var.deletion_protection

  # Pod Identity is used instead of IRSA.
  enable_irsa = false

  addons = merge(local.addons_base, local.addons_observability)

  eks_managed_node_groups = {
    default = {
      name           = "${var.cluster_name}-default"
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = var.node_instance_types
      capacity_type  = "ON_DEMAND"

      min_size     = var.node_min_size
      max_size     = var.node_max_size
      desired_size = var.node_desired_size

      # Spread over every private subnet (=> every AZ).
      subnet_ids = var.private_subnet_ids

      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required"
        http_put_response_hop_limit = 1
      }

      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = var.node_disk_size_gib
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }

      update_config = {
        max_unavailable = 1
      }

      labels = {
        "payme.io/nodegroup" = "default"
      }
    }
  }

  tags = var.tags
}
