###############################################################################
# environments/prod/main.tf
#
# DX NetOps Production Environment
#
# Purpose: Live production databases serving all DX NetOps components
# Features:
#   - db.r6g.xlarge (MySQL) — optimised for SRMDB and Event Manager workloads
#   - db.r6g.large (PostgreSQL) — portal services
#   - Multi-AZ enabled for both RDS engines (automatic failover)
#   - Storage encryption with customer-managed KMS (via modules)
#   - Enhanced Monitoring (60s) + Performance Insights (7-day retention)
#   - 14-day backup retention for point-in-time recovery
#   - Deletion protection ON — requires manual disable before destroy
#   - Vertica cluster: 3-node r6i.4xlarge for NetOps Flow analytics
#   - CloudWatch alarms routed to PagerDuty via SNS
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
      Environment = "prod"
      ManagedBy   = "Terraform"
      Owner       = "netops-dba-team"
      CostCenter  = var.cost_center
      Compliance  = "SOC2"
    }
  }
}

###############################################################################
# MySQL — SRMDB and Event Manager (production)
#
# Instance sizing rationale:
#   db.r6g.xlarge: 4 vCPU, 32 GB RAM — supports:
#     - SRMDB: historical SLA data, ~500 GB, 50 concurrent report queries
#     - Event Manager: burst writes during network fault storms (up to 1K events/s)
#     - Portal config: OLTP, connection pool of 200 from portal cluster
#   Graviton2 (r6g) provides ~20% better price-performance vs Intel r5
#
# Multi-AZ: Mandatory for prod. RDS standby is in a different AZ.
# Failover: DNS propagates in ~30s; app connection pools must handle reconnect.
###############################################################################

module "mysql" {
  source = "../../modules/mysql"

  environment  = "prod"
  db_name      = var.mysql_db_name
  username     = var.mysql_username
  password     = var.mysql_password

  instance_class        = "db.r6g.xlarge"
  allocated_storage     = 500
  max_allocated_storage = 2000  # Allow autoscaling up to 2 TB
  multi_az              = true
  backup_retention_period = 14
  backup_window           = "02:00-03:00"
  maintenance_window      = "Sun:04:00-Sun:05:00"

  vpc_id              = var.vpc_id
  subnet_ids          = var.private_subnet_ids
  allowed_cidr_blocks = var.app_cidr_blocks

  deletion_protection = true   # Protect against accidental destroy
  skip_final_snapshot = false  # Always take final snapshot before deletion
  apply_immediately   = false  # Never apply immediately in prod

  auto_minor_version_upgrade = false  # Manual minor upgrades in prod via change control

  enhanced_monitoring_interval   = 60
  performance_insights_enabled   = true
  performance_insights_retention = 7  # 7 days free; increase to 731 for long-term

  alarm_sns_arns = var.alarm_sns_arns

  tags = {
    Component   = "MySQL"
    Tier        = "database"
    DataClass   = "sensitive"
    BackupTier  = "critical"
  }
}

###############################################################################
# PostgreSQL — Portal Services (production)
#
# Instance sizing rationale:
#   db.r6g.large: 2 vCPU, 16 GB RAM — portal services are session-oriented
#   pgBouncer recommended in front of RDS for connection pooling (K8s DaemonSet)
###############################################################################

module "postgresql" {
  source = "../../modules/postgresql"

  environment  = "prod"
  db_name      = var.postgres_db_name
  username     = var.postgres_username
  password     = var.postgres_password

  instance_class        = "db.r6g.large"
  allocated_storage     = 200
  max_allocated_storage = 1000
  multi_az              = true
  backup_retention_period = 14
  backup_window           = "03:00-04:00"
  maintenance_window      = "Sun:05:00-Sun:06:00"

  vpc_id              = var.vpc_id
  subnet_ids          = var.private_subnet_ids
  allowed_cidr_blocks = var.app_cidr_blocks

  deletion_protection = true
  skip_final_snapshot = false
  apply_immediately   = false

  auto_minor_version_upgrade = false

  enhanced_monitoring_interval   = 60
  performance_insights_enabled   = true
  performance_insights_retention = 7

  alarm_sns_arns = var.alarm_sns_arns

  tags = {
    Component   = "PostgreSQL"
    Tier        = "database"
    DataClass   = "sensitive"
    BackupTier  = "critical"
  }
}

###############################################################################
# Vertica Cluster — NetOps Flow Analytics (production)
#
# 3-node cluster with K-safety=1:
#   - r6i.4xlarge: 16 vCPU, 128 GB RAM per node (optimised for Vertica MPP)
#   - 2 TB gp3 data volume per node @ 6000 IOPS, 500 MB/s throughput
#   - Catalog volume: 100 GB per node
# Scale to 5 nodes (K-safety=2) if Flow ingestion > 200K flows/second.
###############################################################################

module "vertica" {
  source = "../../modules/vertica"

  environment  = "prod"
  cluster_name = var.vertica_cluster_name
  node_count   = 3
  instance_type = "r6i.4xlarge"

  data_volume_size       = 2000  # 2 TB per node
  data_volume_iops       = 6000
  data_volume_throughput = 500

  vpc_id              = var.vpc_id
  subnet_ids          = [var.private_subnet_ids[0]]  # All nodes same AZ for placement group
  allowed_cidr_blocks = var.app_cidr_blocks
  admin_cidr_blocks   = var.admin_cidr_blocks
  key_name            = var.ec2_key_name

  vertica_package_bucket = var.vertica_package_bucket
  vertica_backup_bucket  = var.vertica_backup_bucket

  alarm_sns_arns = var.alarm_sns_arns

  tags = {
    Component   = "Vertica"
    Tier        = "analytics"
    DataClass   = "internal"
    BackupTier  = "standard"
  }
}

###############################################################################
# Outputs
###############################################################################

output "mysql_endpoint" {
  description = "MySQL prod endpoint (DNS name — use in application configs)"
  value       = module.mysql.endpoint
}

output "mysql_port" {
  value = module.mysql.port
}

output "mysql_arn" {
  value = module.mysql.arn
}

output "mysql_connection_string" {
  value     = module.mysql.connection_string
  sensitive = false
}

output "postgres_endpoint" {
  description = "PostgreSQL prod endpoint"
  value       = module.postgresql.endpoint
}

output "postgres_port" {
  value = module.postgresql.port
}

output "postgres_jdbc_url" {
  value = module.postgresql.jdbc_url
}

output "vertica_node_ips" {
  description = "Private IPs of all Vertica cluster nodes"
  value       = module.vertica.node_private_ips
}

output "vertica_primary_ip" {
  description = "IP of the primary Vertica node (initiator)"
  value       = module.vertica.primary_node_ip
}

output "vertica_jdbc_url" {
  description = "JDBC URL for DX NetOps Flow to connect to Vertica"
  value       = module.vertica.vertica_jdbc_url
}

output "vertica_ansible_inventory" {
  description = "Ansible inventory snippet for Vertica cluster"
  value       = module.vertica.ansible_inventory_snippet
}
