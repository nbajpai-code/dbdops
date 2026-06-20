###############################################################################
# modules/postgresql/main.tf
#
# AWS RDS PostgreSQL 15 module for Broadcom DX NetOps
#
# DX NetOps uses PostgreSQL for:
#   - NetOps Portal services running in containerised/cloud-native mode
#   - Kubernetes-deployed DX NetOps microservices that prefer PG over MySQL
#   - CA Performance Manager portal in newer cloud deployments
#   - Audit logging and RBAC configuration persistence
#
# PostgreSQL is preferred for cloud-native DX NetOps deployments due to:
#   - Better support for JSONB (used in portal widget configs)
#   - Logical replication for zero-downtime upgrades
#   - pg_partman for time-series event table partitioning
###############################################################################

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

###############################################################################
# Data Sources
###############################################################################

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

###############################################################################
# KMS Key for RDS Encryption
###############################################################################

resource "aws_kms_key" "rds_postgresql" {
  description             = "KMS key for DX NetOps PostgreSQL RDS - ${var.environment}"
  deletion_window_in_days = 14
  enable_key_rotation     = true

  tags = merge(var.tags, {
    Name = "dx-netops-postgresql-kms-${var.environment}"
  })
}

resource "aws_kms_alias" "rds_postgresql" {
  name          = "alias/dx-netops-postgresql-${var.environment}"
  target_key_id = aws_kms_key.rds_postgresql.key_id
}

###############################################################################
# DB Subnet Group
###############################################################################

resource "aws_db_subnet_group" "postgresql" {
  name        = "dx-netops-postgresql-${var.environment}"
  subnet_ids  = var.subnet_ids
  description = "Private subnet group for DX NetOps PostgreSQL (${var.environment})"

  tags = merge(var.tags, {
    Name = "dx-netops-postgresql-subnet-group-${var.environment}"
  })
}

###############################################################################
# Security Group
# Allows PostgreSQL traffic (5432) from application subnets.
# DX NetOps portal microservices and Kubernetes node groups connect here.
###############################################################################

resource "aws_security_group" "postgresql" {
  name        = "dx-netops-postgresql-${var.environment}"
  description = "Security group for DX NetOps PostgreSQL RDS (${var.environment})"
  vpc_id      = var.vpc_id

  ingress {
    description = "PostgreSQL from DX NetOps app servers and K8s nodes"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  ingress {
    description = "PostgreSQL self-referencing (DBA tools / migrations)"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    self        = true
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, {
    Name = "dx-netops-postgresql-sg-${var.environment}"
  })

  lifecycle {
    create_before_destroy = true
  }
}

###############################################################################
# DB Parameter Group
#
# Tuned for DX NetOps PostgreSQL workloads:
#   - Portal services: many short OLTP transactions (session state, dashboard)
#   - Event tables use time-series partitioning (pg_partman) — vacuum tuning important
#   - JSONB columns for widget config — statistics targets help planner
#
# Key tuning rationale:
#   shared_buffers           = ~25% RAM (RDS auto-sets but parameter overrides here)
#   work_mem                 = Per-sort memory; portal queries sort device lists
#   maintenance_work_mem     = Used by VACUUM, CREATE INDEX — important for pg_partman
#   effective_cache_size     = Planner assumption; set to ~75% RAM
#   checkpoint_completion_target = 0.9 reduces checkpoint I/O spikes
#   log_min_duration_statement = Capture slow queries (similar to MySQL slow log)
#   autovacuum_*             = Tuned for high-churn event tables
#   max_connections          = Sized for portal connection pooling (use pgBouncer
#                               in front of RDS for connection multiplexing)
###############################################################################

resource "aws_db_parameter_group" "postgresql" {
  name        = "dx-netops-postgresql15-${var.environment}"
  family      = "postgres15"
  description = "DX NetOps optimised PostgreSQL 15 parameters (${var.environment})"

  # ── Memory & Planning ────────────────────────────────────────────────────────
  parameter {
    name  = "shared_buffers"
    value = "{DBInstanceClassMemory/32768}"
    # ~25% RAM expressed in 8kB pages; RDS uses this formula
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "effective_cache_size"
    value = "{DBInstanceClassMemory/16384}"
    # ~75% RAM; tells planner how much OS cache is available
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "work_mem"
    value = "65536" # 64 MB per sort/hash; with 200 connections, set conservatively
    apply_method = "immediate"
  }

  parameter {
    name  = "maintenance_work_mem"
    value = "1048576" # 1 GB for VACUUM and pg_partman maintenance operations
    apply_method = "immediate"
  }

  # ── WAL / Checkpointing ──────────────────────────────────────────────────────
  parameter {
    name  = "checkpoint_completion_target"
    value = "0.9"
    # Spread checkpoint writes over 90% of checkpoint interval
    apply_method = "immediate"
  }

  parameter {
    name  = "wal_buffers"
    value = "16384" # 128 MB — improves write throughput during event bursts
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "max_wal_size"
    value = "4096" # 4 GB — reduces checkpoint frequency
    apply_method = "immediate"
  }

  # ── Connections ──────────────────────────────────────────────────────────────
  parameter {
    name  = "max_connections"
    value = "400"
    # Recommend pgBouncer in transaction mode to multiplex portal connections.
    # Pool: portal(100) + K8s services(100) + DBA(50) + monitoring(50) = 300
    apply_method = "pending-reboot"
  }

  # ── Logging & Slow Query ─────────────────────────────────────────────────────
  parameter {
    name  = "log_min_duration_statement"
    value = "2000" # Log queries > 2 seconds (milliseconds)
    apply_method = "immediate"
  }

  parameter {
    name  = "log_checkpoints"
    value = "1"
    apply_method = "immediate"
  }

  parameter {
    name  = "log_connections"
    value = "1"
    apply_method = "immediate"
  }

  parameter {
    name  = "log_disconnections"
    value = "1"
    apply_method = "immediate"
  }

  parameter {
    name  = "log_lock_waits"
    value = "1"
    # Important for diagnosing portal UI hangs caused by lock contention
    apply_method = "immediate"
  }

  parameter {
    name  = "log_temp_files"
    value = "0" # Log all temp files — helps tune work_mem
    apply_method = "immediate"
  }

  parameter {
    name  = "log_autovacuum_min_duration"
    value = "0" # Log all autovacuum runs — critical for monitoring event table bloat
    apply_method = "immediate"
  }

  # ── Autovacuum Tuning ────────────────────────────────────────────────────────
  # DX NetOps event tables have high churn — rows inserted then aged out.
  # Aggressive autovacuum prevents table bloat and planner statistics staleness.
  parameter {
    name  = "autovacuum_vacuum_scale_factor"
    value = "0.02" # VACUUM when 2% of table is dead rows (vs default 20%)
    apply_method = "immediate"
  }

  parameter {
    name  = "autovacuum_analyze_scale_factor"
    value = "0.01" # ANALYZE when 1% of table changed
    apply_method = "immediate"
  }

  parameter {
    name  = "autovacuum_max_workers"
    value = "5" # More workers for parallel table maintenance
    apply_method = "pending-reboot"
  }

  # ── Statistics & Planner ─────────────────────────────────────────────────────
  parameter {
    name  = "default_statistics_target"
    value = "200"
    # Higher statistics for better query plans on JSONB device metric columns
    apply_method = "immediate"
  }

  parameter {
    name  = "random_page_cost"
    value = "1.1"
    # Close to seq_page_cost for SSD/EBS gp3 — encourages index scans
    apply_method = "immediate"
  }

  # ── Extensions (must be in shared_preload_libraries) ─────────────────────────
  parameter {
    name  = "shared_preload_libraries"
    value = "pg_stat_statements,auto_explain,pg_partman_bgw"
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "pg_stat_statements.max"
    value = "10000"
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "pg_stat_statements.track"
    value = "all"
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "auto_explain.log_min_duration"
    value = "5000" # Auto-EXPLAIN queries taking > 5s
    apply_method = "immediate"
  }

  tags = merge(var.tags, {
    Name = "dx-netops-postgresql15-params-${var.environment}"
  })
}

###############################################################################
# IAM Role for Enhanced Monitoring
###############################################################################

resource "aws_iam_role" "rds_monitoring" {
  name = "dx-netops-postgresql-monitoring-${var.environment}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "monitoring.rds.amazonaws.com" }
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

###############################################################################
# RDS PostgreSQL Instance
###############################################################################

resource "aws_db_instance" "postgresql" {
  # ── Identity ─────────────────────────────────────────────────────────────────
  identifier = "dx-netops-postgresql-${var.environment}"
  db_name    = var.db_name

  # ── Engine ───────────────────────────────────────────────────────────────────
  engine               = "postgres"
  engine_version       = "15.5"
  instance_class       = var.instance_class
  parameter_group_name = aws_db_parameter_group.postgresql.name

  # ── Storage ───────────────────────────────────────────────────────────────────
  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds_postgresql.arn

  # ── Credentials ───────────────────────────────────────────────────────────────
  username = var.username
  password = var.password

  # ── Network ───────────────────────────────────────────────────────────────────
  db_subnet_group_name   = aws_db_subnet_group.postgresql.name
  vpc_security_group_ids = [aws_security_group.postgresql.id]
  publicly_accessible    = false
  port                   = 5432

  # ── High Availability ─────────────────────────────────────────────────────────
  multi_az = var.multi_az

  # ── Backup ────────────────────────────────────────────────────────────────────
  backup_retention_period  = var.backup_retention_period
  backup_window            = var.backup_window
  delete_automated_backups = false
  copy_tags_to_snapshot    = true

  # ── Maintenance ───────────────────────────────────────────────────────────────
  maintenance_window          = var.maintenance_window
  auto_minor_version_upgrade  = var.auto_minor_version_upgrade
  allow_major_version_upgrade = false

  # ── Monitoring ────────────────────────────────────────────────────────────────
  monitoring_interval             = var.enhanced_monitoring_interval
  monitoring_role_arn             = aws_iam_role.rds_monitoring.arn
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
  performance_insights_enabled    = var.performance_insights_enabled
  performance_insights_kms_key_id = aws_kms_key.rds_postgresql.arn
  performance_insights_retention_period = var.performance_insights_retention

  # ── Protection ────────────────────────────────────────────────────────────────
  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "dx-netops-postgresql-${var.environment}-final-${formatdate("YYYYMMDD", timestamp())}"
  apply_immediately         = var.apply_immediately

  tags = merge(var.tags, {
    Name = "dx-netops-postgresql-${var.environment}"
  })

  depends_on = [
    aws_db_subnet_group.postgresql,
    aws_db_parameter_group.postgresql,
    aws_iam_role_policy_attachment.rds_monitoring,
  ]
}

###############################################################################
# CloudWatch Alarms
###############################################################################

resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "dx-netops-postgresql-${var.environment}-cpu-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "CPUUtilization"
  namespace           = "AWS/RDS"
  period              = 300
  statistic           = "Average"
  threshold           = 80
  alarm_description   = "DX NetOps PostgreSQL CPU above 80% — portal service degradation risk"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.postgresql.id
  }

  alarm_actions = var.alarm_sns_arns
  ok_actions    = var.alarm_sns_arns
  tags          = var.tags
}

resource "aws_cloudwatch_metric_alarm" "storage_low" {
  alarm_name          = "dx-netops-postgresql-${var.environment}-storage-low"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 2
  metric_name         = "FreeStorageSpace"
  namespace           = "AWS/RDS"
  period              = 300
  statistic           = "Average"
  threshold           = 5368709120 # 5 GB in bytes
  alarm_description   = "DX NetOps PostgreSQL free storage below 5 GB"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.postgresql.id
  }

  alarm_actions = var.alarm_sns_arns
  ok_actions    = var.alarm_sns_arns
  tags          = var.tags
}

resource "aws_cloudwatch_metric_alarm" "connections_high" {
  alarm_name          = "dx-netops-postgresql-${var.environment}-connections-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "DatabaseConnections"
  namespace           = "AWS/RDS"
  period              = 60
  statistic           = "Average"
  threshold           = 350
  alarm_description   = "DX NetOps PostgreSQL connections above 350 — consider scaling pgBouncer pool"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.postgresql.id
  }

  alarm_actions = var.alarm_sns_arns
  ok_actions    = var.alarm_sns_arns
  tags          = var.tags
}
