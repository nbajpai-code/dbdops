###############################################################################
# environments/dev/main.tf
#
# DX NetOps Development Environment
#
# Purpose: Developer testing, feature validation, schema migrations
# Constraints:
#   - Minimal instance sizes to reduce cost
#   - No Multi-AZ (downtime acceptable)
#   - Short backup retention (3 days)
#   - Deletion protection OFF (easy teardown for dev iterations)
#   - No Vertica cluster (dev uses a single-node Vertica on EC2 or mock)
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
      Environment = "dev"
      ManagedBy   = "Terraform"
      Owner       = "netops-dba-team"
      CostCenter  = var.cost_center
    }
  }
}

###############################################################################
# MySQL — SRMDB and Event Manager (dev)
# db.t3.medium is the minimum viable class for MySQL 8.0 with the custom
# parameter group. The portal team runs local Docker MySQL for unit tests;
# this instance is shared across integration test suites.
###############################################################################

module "mysql" {
  source = "../../modules/mysql"

  environment  = "dev"
  db_name      = var.mysql_db_name
  username     = var.mysql_username
  password     = var.mysql_password

  instance_class        = "db.t3.medium"
  allocated_storage     = 50
  max_allocated_storage = 100
  multi_az              = false
  backup_retention_period = 3
  backup_window           = "02:00-03:00"
  maintenance_window      = "Sun:04:00-Sun:05:00"

  vpc_id              = var.vpc_id
  subnet_ids          = var.private_subnet_ids
  allowed_cidr_blocks = var.app_cidr_blocks

  deletion_protection = false
  skip_final_snapshot = true
  apply_immediately   = true

  # Dev: 60s Enhanced Monitoring is sufficient; Performance Insights disabled
  # to save cost — enable if profiling slow SRMDB queries.
  enhanced_monitoring_interval = 60
  performance_insights_enabled = false

  alarm_sns_arns = var.alarm_sns_arns

  tags = {
    Component = "MySQL"
    Tier      = "database"
  }
}

###############################################################################
# PostgreSQL — Portal Services (dev)
# db.t3.medium with gp3 storage. Dev portal microservices connect here.
# PostgreSQL chosen for dev to mirror the cloud-native prod deployment.
###############################################################################

module "postgresql" {
  source = "../../modules/postgresql"

  environment  = "dev"
  db_name      = var.postgres_db_name
  username     = var.postgres_username
  password     = var.postgres_password

  instance_class        = "db.t3.medium"
  allocated_storage     = 30
  max_allocated_storage = 80
  multi_az              = false
  backup_retention_period = 3
  backup_window           = "03:00-04:00"
  maintenance_window      = "Sun:05:00-Sun:06:00"

  vpc_id              = var.vpc_id
  subnet_ids          = var.private_subnet_ids
  allowed_cidr_blocks = var.app_cidr_blocks

  deletion_protection = false
  skip_final_snapshot = true
  apply_immediately   = true

  enhanced_monitoring_interval = 60
  performance_insights_enabled = false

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
  description = "MySQL endpoint for dev environment"
  value       = module.mysql.endpoint
}

output "mysql_port" {
  value = module.mysql.port
}

output "mysql_connection_string" {
  description = "JDBC connection string for DX NetOps dev MySQL"
  value       = module.mysql.connection_string
}

output "postgres_endpoint" {
  description = "PostgreSQL endpoint for dev environment"
  value       = module.postgresql.endpoint
}

output "postgres_port" {
  value = module.postgresql.port
}

output "postgres_jdbc_url" {
  description = "JDBC URL for DX NetOps dev PostgreSQL"
  value       = module.postgresql.jdbc_url
}
