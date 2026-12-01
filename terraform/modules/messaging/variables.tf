variable "name_prefix" {
  description = "Queue name prefix, e.g. payme-dev (queues become <prefix>-transfer-events[-dlq])."
  type        = string
}

variable "visibility_timeout_seconds" {
  description = "How long a received message is hidden from other consumers. Must exceed worst-case processing time."
  type        = number
  default     = 60
}

variable "message_retention_seconds" {
  description = "Main queue retention (default 4 days)."
  type        = number
  default     = 345600
}

variable "max_receive_count" {
  description = "Receives before a message is moved to the DLQ."
  type        = number
  default     = 5
}
