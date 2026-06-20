###############################################################################
# modules/mysql/outputs.tf
#
# Outputs from the DX NetOps MySQL RDS module.
# These values are consumed by:
#   - Ansible dynamic inventory generation scripts
#   - DX NetOps application configuration management
#   - Other Terraform modules (e.g., application tier)
###############################################################################

output "endpoint" {
  description = "The DNS hostname of the RDS MySQL instance. Use this in DX NetOps application configurations (portal.properties, srmdb.properties)."
  value       = aws_db_instance.mysql.address
}

output "port" {
  description = "The port on which the MySQL instance accepts connections (default: 3306)."
  value       = aws_db_instance.mysql.port
}

output "db_name" {
  description = "The name of the initial database created on the instance."
  value       = aws_db_instance.mysql.db_name
}

output "resource_id" {
  description = "The RDS resource ID (e.g., db-ABCDEFGHIJKLMNOP). Used in CloudWatch metrics and IAM resource policies."
  value       = aws_db_instance.mysql.resource_id
}

output "arn" {
  description = "Amazon Resource Name (ARN) of the RDS instance. Used for IAM policies and tagging."
  value       = aws_db_instance.mysql.arn
}

output "connection_string" {
  description = "Full JDBC connection string for DX NetOps applications. Password must be appended separately."
  value       = "jdbc:mysql://${aws_db_instance.mysql.address}:${aws_db_instance.mysql.port}/${aws_db_instance.mysql.db_name}?useSSL=true&serverTimezone=UTC&characterEncoding=UTF-8"
  sensitive   = false
}

output "security_group_id" {
  description = "ID of the security group attached to the RDS instance. Add application server SGs as inbound sources."
  value       = aws_security_group.mysql.id
}

output "kms_key_arn" {
  description = "ARN of the KMS key used for RDS storage encryption."
  value       = aws_kms_key.rds_mysql.arn
}

output "instance_id" {
  description = "The RDS instance identifier."
  value       = aws_db_instance.mysql.id
}

output "availability_zone" {
  description = "The AZ where the primary RDS instance is located."
  value       = aws_db_instance.mysql.availability_zone
}

output "multi_az" {
  description = "Whether Multi-AZ is enabled on this instance."
  value       = aws_db_instance.mysql.multi_az
}

output "engine_version_actual" {
  description = "The actual MySQL engine version running (may differ from requested if minor auto-upgrade occurred)."
  value       = aws_db_instance.mysql.engine_version_actual
}

output "parameter_group_name" {
  description = "The name of the parameter group applied to this instance. Reference for audit purposes."
  value       = aws_db_parameter_group.mysql.name
}

output "monitoring_role_arn" {
  description = "ARN of the IAM role used for Enhanced Monitoring. Reference for IAM audits."
  value       = aws_iam_role.rds_monitoring.arn
}
