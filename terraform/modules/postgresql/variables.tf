###############################################################################
# modules/postgresql/variables.tf
#
# Input variables for the DX NetOps PostgreSQL RDS module.
###############################################################################

variable "environment" {
  description = "Deployment environment name (dev, staging, prod)."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "db_name" {
  description = <<-EOT
    Name of the initial database to create. DX NetOps uses:
      netops_portal  — Portal services, user sessions, dashboard config
      portal_audit   — Audit log persistence for RBAC events
  EOT
  type        = string
  default     = "netops_portal"
}

variable "username" {
  description = "Master username for the PostgreSQL instance."
  type        = string
  default     = "portaladmin"
}

variable "password" {
  description = "Master password for the PostgreSQL instance. Must be sourced from a secret store."
  type        = string
  sensitive   = true
}

variable "instance_class" {
  description = <<-EOT
    RDS instance class. Recommended sizes:
      dev     : db.t3.medium  (2 vCPU, 4 GB RAM)
      staging : db.r6g.large  (2 vCPU, 16 GB RAM)
      prod    : db.r6g.xlarge (4 vCPU, 32 GB RAM)
  EOT
  type        = string
  default     = "db.t3.medium"
}

variable "allocated_storage" {
  description = "Initial allocated storage in GB."
  type        = number
  default     = 50

  validation {
    condition     = var.allocated_storage >= 20
    error_message = "Minimum allocated_storage for PostgreSQL RDS is 20 GB."
  }
}

variable "max_allocated_storage" {
  description = "Maximum storage autoscaling limit in GB."
  type        = number
  default     = 200
}

variable "multi_az" {
  description = "Enable Multi-AZ deployment for high availability."
  type        = bool
  default     = false
}

variable "vpc_id" {
  description = "VPC ID where the RDS instance will be deployed."
  type        = string
}

variable "subnet_ids" {
  description = "List of private subnet IDs for the DB subnet group."
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = "List of CIDR blocks allowed to connect on port 5432."
  type        = list(string)
  default     = []
}

variable "backup_retention_period" {
  description = "Number of days to retain automated backups (0-35)."
  type        = number
  default     = 7

  validation {
    condition     = var.backup_retention_period >= 0 && var.backup_retention_period <= 35
    error_message = "backup_retention_period must be between 0 and 35."
  }
}

variable "backup_window" {
  description = "Daily time range for automated backups (UTC). Format: 'hh24:mi-hh24:mi'."
  type        = string
  default     = "03:00-04:00"
}

variable "maintenance_window" {
  description = "Weekly maintenance window (UTC). Format: 'ddd:hh24:mi-ddd:hh24:mi'."
  type        = string
  default     = "Sun:05:00-Sun:06:00"
}

variable "auto_minor_version_upgrade" {
  description = "Allow RDS to automatically apply minor version upgrades."
  type        = bool
  default     = true
}

variable "enhanced_monitoring_interval" {
  description = "Enhanced Monitoring interval in seconds. Valid values: 0, 1, 5, 10, 15, 30, 60."
  type        = number
  default     = 60

  validation {
    condition     = contains([0, 1, 5, 10, 15, 30, 60], var.enhanced_monitoring_interval)
    error_message = "enhanced_monitoring_interval must be one of: 0, 1, 5, 10, 15, 30, 60."
  }
}

variable "performance_insights_enabled" {
  description = "Enable Performance Insights."
  type        = bool
  default     = true
}

variable "performance_insights_retention" {
  description = "Performance Insights data retention in days. 7 = free tier; 731 = 2 years."
  type        = number
  default     = 7
}

variable "alarm_sns_arns" {
  description = "List of SNS topic ARNs to notify for CloudWatch alarms."
  type        = list(string)
  default     = []
}

variable "deletion_protection" {
  description = "Enable deletion protection."
  type        = bool
  default     = false
}

variable "skip_final_snapshot" {
  description = "Skip final snapshot on destroy."
  type        = bool
  default     = true
}

variable "apply_immediately" {
  description = "Apply changes immediately vs during next maintenance window."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Map of tags to apply to all resources."
  type        = map(string)
  default     = {}
}
