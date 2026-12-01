output "address" {
  description = "DB hostname only (no port)."
  value       = aws_db_instance.this.address
}

output "port" {
  description = "DB port."
  value       = aws_db_instance.this.port
}

output "database_name" {
  description = "Initial database name."
  value       = aws_db_instance.this.db_name
}

output "master_username" {
  description = "Master user name."
  value       = aws_db_instance.this.username
}

output "master_secret_arn" {
  description = "ARN of the RDS-managed Secrets Manager secret holding the master credentials ({\"username\",\"password\"})."
  value       = aws_db_instance.this.master_user_secret[0].secret_arn
}

output "master_secret_name" {
  description = "Name of the RDS-managed master secret."
  value       = data.aws_secretsmanager_secret.master.name
}

output "kms_key_arn" {
  description = "CMK encrypting storage and the master secret (consumers of the secret need kms:Decrypt on it)."
  value       = aws_kms_key.rds.arn
}

output "security_group_id" {
  description = "RDS security group ID."
  value       = aws_security_group.rds.id
}

output "identifier" {
  value = aws_db_instance.this.identifier
}

output "arn" {
  value = aws_db_instance.this.arn
}
