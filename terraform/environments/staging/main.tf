###############################################################################
# environments/staging/main.tf
#
# DX NetOps Staging Environment
#
# Purpose: Pre-production validation, performance testing, UAT
# Constraints:
#   - Medium instance sizes (r6g.large) — mirrors prod class but smaller
#   - Single-AZ (cost saving vs prod multi-AZ)
#   - 7-day backup retention
#   - Deletion protection OFF (staging can be rebuilt from prod snapshots)
#   - Enhanced Monitoring enabled for perf testing insights
#   - Performance Insights enabled to validate query tuning before prod deploy
###############################################################################

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Product     = "DX-NetOps"
      Environment = "staging"
      ManagedBy   = "Terraform"
      Owner       = "netops-dba-team"
      CostCenter  = var.cost_center
    }
  }
}

###############################################################################
# MySQL — SRMDB and Event Manager (staging)
# r6g.large provides ARM Graviton2 processors — 20% cost savings over x86
# with similar or better performance for MySQL InnoDB workloads.
###############################################################################

module "mysql" {
  source = "../../modules/mysql"

  environment  = "staging"
  db_name      = var.mysql_db_name
  username     = var.mysql_username
  password     = var.mysql_password

  instance_class        = "db.r6g.large"
  allocated_storage     = 200
  max_allocated_storage = 500
  multi_az              = false  # Staging: single-AZ to reduce cost
  backup_retention_period = 7
  backup_window           = "02:00-03:00"
  maintenance_window      = "Sun:04:00-Sun:05:00"

  vpc_id              = var.vpc_id
  subnet_ids          = var.private_subnet_ids
  allowed_cidr_blocks = var.app_cidr_blocks

  deletion_protection = false
  skip_final_snapshot = false  # Keep final snapshot for staging for rollback
  apply_immediately   = false  # Apply during maintenance window like prod

  enhanced_monitoring_interval = 60
  performance_insights_enabled = true
  performance_insights_retention = 7

  alarm_sns_arns = var.alarm_sns_arns

  tags = {
    Component = "MySQL"
    Tier      = "database"
  }
}

###############################################################################
# PostgreSQL — Portal Services (staging)
###############################################################################

module "postgresql" {
  source = "../../modules/postgresql"

  environment  = "staging"
  db_name      = var.postgres_db_name
  username     = var.postgres_username
  password     = var.postgres_password

  instance_class        = "db.r6g.large"
  allocated_storage     = 100
  max_allocated_storage = 300
  multi_az              = false
  backup_retention_period = 7
  backup_window           = "03:00-04:00"
  maintenance_window      = "Sun:05:00-Sun:06:00"

  vpc_id              = var.vpc_id
  subnet_ids          = var.private_subnet_ids
  allowed_cidr_blocks = var.app_cidr_blocks

  deletion_protection = false
  skip_final_snapshot = false
  apply_immediately   = false

  enhanced_monitoring_interval = 60
  performance_insights_enabled = true
  performance_insights_retention = 7

  alarm_sns_arns = var.alarm_sns_arns

  tags = {
    Component = "PostgreSQL"
    Tier      = "database"
  }
}

###############################################################################
# Outputs
###############################################################################

output "mysql_endpoint" {
  description = "MySQL endpoint for staging environment"
  value       = module.mysql.endpoint
}

output "mysql_port" {
  value = module.mysql.port
}

output "mysql_connection_string" {
  value = module.mysql.connection_string
}

output "postgres_endpoint" {
  description = "PostgreSQL endpoint for staging environment"
  value       = module.postgresql.endpoint
}

output "postgres_port" {
  value = module.postgresql.port
}

output "postgres_jdbc_url" {
  value = module.postgresql.jdbc_url
}
