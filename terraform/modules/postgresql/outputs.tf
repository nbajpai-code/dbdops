###############################################################################
# modules/postgresql/outputs.tf
#
# Outputs from the DX NetOps PostgreSQL RDS module.
###############################################################################

output "endpoint" {
  description = "The DNS hostname of the PostgreSQL RDS instance. Use in DX NetOps portal service configurations."
  value       = aws_db_instance.postgresql.address
}

output "port" {
  description = "The port on which the PostgreSQL instance accepts connections (default: 5432)."
  value       = aws_db_instance.postgresql.port
}

output "db_name" {
  description = "The name of the initial database created."
  value       = aws_db_instance.postgresql.db_name
}

output "resource_id" {
  description = "The RDS resource ID. Used in CloudWatch metrics and IAM resource policies."
  value       = aws_db_instance.postgresql.resource_id
}

output "arn" {
  description = "Amazon Resource Name (ARN) of the RDS instance."
  value       = aws_db_instance.postgresql.arn
}

output "jdbc_url" {
  description = "JDBC connection URL for DX NetOps portal services."
  value       = "jdbc:postgresql://${aws_db_instance.postgresql.address}:${aws_db_instance.postgresql.port}/${aws_db_instance.postgresql.db_name}?sslmode=require"
  sensitive   = false
}

output "security_group_id" {
  description = "ID of the security group attached to the RDS instance."
  value       = aws_security_group.postgresql.id
}

output "kms_key_arn" {
  description = "ARN of the KMS key used for RDS storage encryption."
  value       = aws_kms_key.rds_postgresql.arn
}

output "instance_id" {
  description = "The RDS instance identifier."
  value       = aws_db_instance.postgresql.id
}

output "availability_zone" {
  description = "The AZ where the primary RDS instance is located."
  value       = aws_db_instance.postgresql.availability_zone
}

output "multi_az" {
  description = "Whether Multi-AZ is enabled on this instance."
  value       = aws_db_instance.postgresql.multi_az
}

output "engine_version_actual" {
  description = "The actual PostgreSQL engine version running."
  value       = aws_db_instance.postgresql.engine_version_actual
}

output "parameter_group_name" {
  description = "The name of the parameter group applied."
  value       = aws_db_parameter_group.postgresql.name
}

output "psql_command" {
  description = "Example psql connection command (for DBA use — omit password from logs)."
  value       = "psql -h ${aws_db_instance.postgresql.address} -p ${aws_db_instance.postgresql.port} -U ${aws_db_instance.postgresql.username} -d ${aws_db_instance.postgresql.db_name} --set=sslmode=require"
  sensitive   = false
}
