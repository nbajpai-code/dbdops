###############################################################################
# modules/mysql/variables.tf
#
# Input variables for the DX NetOps MySQL RDS module.
# All sensitive values (password) must be supplied via Terraform Cloud
# variables, AWS Secrets Manager, or environment variables — never hardcoded.
###############################################################################

# ── Identity & Environment ────────────────────────────────────────────────────

variable "environment" {
  description = "Deployment environment name (dev, staging, prod). Used in resource naming and tagging."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

# ── Database Configuration ────────────────────────────────────────────────────

variable "db_name" {
  description = <<-EOT
    Name of the initial database to create. DX NetOps uses:
      srmdb          — Service Response Monitoring (SLA reporting)
      event_manager  — Correlated event/alert persistence
      netops_portal  — Portal configuration, dashboards, user preferences
  EOT
  type        = string
  default     = "srmdb"
}

variable "username" {
  description = "Master username for the MySQL instance. Use a non-default name for security (avoid 'root', 'admin')."
  type        = string
  default     = "srmadmin"
}

variable "password" {
  description = "Master password for the MySQL instance. Must be sourced from a secret store — never commit to VCS."
  type        = string
  sensitive   = true
}

# ── Compute ───────────────────────────────────────────────────────────────────

variable "instance_class" {
  description = <<-EOT
    RDS instance class. Recommended sizes by environment:
      dev     : db.t3.medium   (2 vCPU, 4 GB RAM)
      staging : db.r6g.large   (2 vCPU, 16 GB RAM)
      prod    : db.r6g.xlarge  (4 vCPU, 32 GB RAM) for SRMDB
                db.r6g.2xlarge (8 vCPU, 64 GB RAM) for high-volume Event Mgr
  EOT
  type        = string
  default     = "db.t3.medium"
}

# ── Storage ───────────────────────────────────────────────────────────────────

variable "allocated_storage" {
  description = <<-EOT
    Initial allocated storage in GB. DX NetOps guidance:
      dev     : 50  GB
      staging : 200 GB
      prod    : 500 GB (srmdb grows ~5 GB/month with default retention)
  EOT
  type        = number
  default     = 50

  validation {
    condition     = var.allocated_storage >= 20
    error_message = "Minimum allocated_storage for MySQL RDS is 20 GB."
  }
}

variable "max_allocated_storage" {
  description = "Maximum storage autoscaling limit in GB. Set to 0 to disable autoscaling."
  type        = number
  default     = 200
}

# ── High Availability ─────────────────────────────────────────────────────────

variable "multi_az" {
  description = <<-EOT
    Enable Multi-AZ deployment for high availability.
    - prod:    true  (mandatory per DX NetOps HA requirements)
    - staging: false (cost saving; test failover manually)
    - dev:     false
    Multi-AZ creates a synchronous standby replica in a different AZ.
    Failover is automatic and typically completes in 60-120 seconds.
  EOT
  type        = bool
  default     = false
}

# ── Network ───────────────────────────────────────────────────────────────────

variable "vpc_id" {
  description = "VPC ID where the RDS instance will be deployed. Must match subnet_ids."
  type        = string
}

variable "subnet_ids" {
  description = "List of private subnet IDs for the DB subnet group. Minimum 2 subnets in different AZs required."
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = <<-EOT
    List of CIDR blocks allowed to connect to MySQL on port 3306.
    Typically the private subnets of DX NetOps application servers.
    Example: ["10.10.1.0/24", "10.10.2.0/24"]
  EOT
  type        = list(string)
  default     = []
}

# ── Backup ────────────────────────────────────────────────────────────────────

variable "backup_retention_period" {
  description = <<-EOT
    Number of days to retain automated backups (0-35).
    DX NetOps compliance guidance:
      dev     : 3  days
      staging : 7  days
      prod    : 14 days (allows point-in-time recovery within a 2-week window)
  EOT
  type        = number
  default     = 7

  validation {
    condition     = var.backup_retention_period >= 0 && var.backup_retention_period <= 35
    error_message = "backup_retention_period must be between 0 and 35."
  }
}

variable "backup_window" {
  description = "Daily time range for automated backups (UTC). Format: 'hh24:mi-hh24:mi'. Must not overlap maintenance_window."
  type        = string
  default     = "02:00-03:00"
}

variable "maintenance_window" {
  description = "Weekly maintenance window (UTC). Format: 'ddd:hh24:mi-ddd:hh24:mi'. Scheduled during low-traffic periods."
  type        = string
  default     = "Sun:04:00-Sun:05:00"
}

variable "auto_minor_version_upgrade" {
  description = "Allow RDS to automatically apply minor version upgrades during the maintenance window."
  type        = bool
  default     = true
}

# ── Monitoring ────────────────────────────────────────────────────────────────

variable "enhanced_monitoring_interval" {
  description = "Enhanced Monitoring metrics collection interval in seconds. Valid values: 0, 1, 5, 10, 15, 30, 60. Set to 0 to disable."
  type        = number
  default     = 60

  validation {
    condition     = contains([0, 1, 5, 10, 15, 30, 60], var.enhanced_monitoring_interval)
    error_message = "enhanced_monitoring_interval must be one of: 0, 1, 5, 10, 15, 30, 60."
  }
}

variable "performance_insights_enabled" {
  description = "Enable Performance Insights for query-level performance analysis. Recommended for prod SRMDB workload tuning."
  type        = bool
  default     = true
}

variable "performance_insights_retention" {
  description = "Performance Insights data retention in days. 7 = free tier; 731 = 2 years (paid)."
  type        = number
  default     = 7
}

# ── Alerting ──────────────────────────────────────────────────────────────────

variable "alarm_sns_arns" {
  description = "List of SNS topic ARNs to notify for CloudWatch alarms. These should route to the DX NetOps on-call rotation."
  type        = list(string)
  default     = []
}

# ── Lifecycle ─────────────────────────────────────────────────────────────────

variable "deletion_protection" {
  description = "Enable deletion protection. Set true for prod to prevent accidental destroy."
  type        = bool
  default     = false
}

variable "skip_final_snapshot" {
  description = "Skip final snapshot on destroy. Set to false for prod to ensure a snapshot is taken before deletion."
  type        = bool
  default     = true
}

variable "apply_immediately" {
  description = "Apply changes immediately vs during next maintenance window. Set to false for prod to avoid mid-day disruptions."
  type        = bool
  default     = false
}

# ── Tags ──────────────────────────────────────────────────────────────────────

variable "tags" {
  description = <<-EOT
    Map of tags to apply to all resources. Required tags:
      Product     = "DX-NetOps"
      Component   = "MySQL"
      Environment = var.environment
      ManagedBy   = "Terraform"
      Owner       = "netops-dba-team"
  EOT
  type        = map(string)
  default     = {}
}
