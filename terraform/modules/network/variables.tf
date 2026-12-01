variable "name" {
  description = "Name prefix for all network resources, e.g. payme-dev."
  type        = string
}

variable "cluster_name" {
  description = "EKS cluster name, used for kubernetes.io/cluster/<name> subnet tags."
  type        = string
}

variable "vpc_cidr" {
  description = "IPv4 CIDR for the VPC. Must be a /16 so the subnet maths in main.tf works."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && endswith(var.vpc_cidr, "/16")
    error_message = "vpc_cidr must be a valid /16 CIDR block."
  }
}

variable "azs" {
  description = "Exactly three Availability Zones."
  type        = list(string)

  validation {
    condition     = length(var.azs) == 3
    error_message = "Provide exactly three AZs."
  }
}

variable "single_nat_gateway" {
  description = "true = one shared NAT gateway (dev, cheaper). false = one NAT gateway per AZ (prod, AZ-independent egress)."
  type        = bool
}

variable "flow_log_retention_days" {
  description = "Retention for VPC flow logs in CloudWatch Logs."
  type        = number
  default     = 365
}

variable "tags" {
  description = "Extra tags (provider default_tags already add Project/Environment/ManagedBy)."
  type        = map(string)
  default     = {}
}
