variable "name_prefix" {
  description = "Prefix for schedule and IAM names, e.g. payme-dev."
  type        = string
}

variable "enabled" {
  description = "Create the office-hours schedules. On for dev, off for prod."
  type        = bool
  default     = true
}

variable "timezone" {
  description = "IANA timezone the cron expressions are evaluated in."
  type        = string
  default     = "Africa/Lagos"
}

variable "cluster_name" {
  type = string
}

variable "node_group_name" {
  description = "Real EKS managed node group name (the module adds a random suffix)."
  type        = string
}

variable "node_group_arn" {
  type = string
}

variable "node_min_size" {
  description = "Daytime minimum nodes (restored at start)."
  type        = number
}

variable "node_max_size" {
  type = number
}

variable "node_desired_size" {
  description = "Daytime desired nodes (restored at start)."
  type        = number
}

variable "db_instance_identifier" {
  type = string
}

variable "db_instance_arn" {
  type = string
}

# Default: Monday-Friday. The database starts 10 minutes before the nodes so the API is
# ready when pods come up, and stops 5 minutes after the nodes so nothing loses its DB mid-shutdown.
variable "db_start_cron" {
  type    = string
  default = "cron(50 7 ? * MON-FRI *)"
}

variable "nodes_start_cron" {
  type    = string
  default = "cron(0 8 ? * MON-FRI *)"
}

variable "nodes_stop_cron" {
  type    = string
  default = "cron(0 17 ? * MON-FRI *)"
}

variable "db_stop_cron" {
  type    = string
  default = "cron(5 17 ? * MON-FRI *)"
}
