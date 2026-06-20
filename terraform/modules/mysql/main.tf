###############################################################################
# modules/mysql/main.tf
#
# AWS RDS MySQL 8.0 module for Broadcom DX NetOps
#
# DX NetOps uses MySQL for:
#   - SRMDB (Service Response Monitoring database) — historical SLA reporting
#   - Event Manager database — correlated alert/event persistence
#   - Portal configuration database — user prefs, dashboards, system settings
#
# This module provisions a production-grade RDS MySQL instance with:
#   - Custom parameter group tuned for DX NetOps workloads
#   - Security group allowing only application subnet ingress
#   - Optional Multi-AZ for HA (required for prod)
#   - Automated backups with configurable retention
#   - Performance Insights enabled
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
# DX NetOps stores sensitive network topology and SLA data — encryption at
# rest is mandatory in all environments above dev.
###############################################################################

resource "aws_kms_key" "rds_mysql" {
  description             = "KMS key for DX NetOps MySQL RDS - ${var.environment}"
  deletion_window_in_days = 14
  enable_key_rotation     = true

  tags = merge(var.tags, {
    Name = "dx-netops-mysql-kms-${var.environment}"
  })
}

resource "aws_kms_alias" "rds_mysql" {
  name          = "alias/dx-netops-mysql-${var.environment}"
  target_key_id = aws_kms_key.rds_mysql.key_id
}

###############################################################################
# DB Subnet Group
# RDS must be confined to private subnets — DX NetOps application servers
# connect via private DNS; no public endpoint is ever created.
###############################################################################

resource "aws_db_subnet_group" "mysql" {
  name        = "dx-netops-mysql-${var.environment}"
  subnet_ids  = var.subnet_ids
  description = "Private subnet group for DX NetOps MySQL (${var.environment})"

  tags = merge(var.tags, {
    Name = "dx-netops-mysql-subnet-group-${var.environment}"
  })
}

###############################################################################
# Security Group
# Allows MySQL traffic (3306) from specified CIDR blocks.
# In DX NetOps, these are typically the app server subnets running
# the CA Performance Manager and CA Spectrum components.
###############################################################################

resource "aws_security_group" "mysql" {
  name        = "dx-netops-mysql-${var.environment}"
  description = "Security group for DX NetOps MySQL RDS (${var.environment})"
  vpc_id      = var.vpc_id

  # Allow MySQL access from application server subnets
  ingress {
    description = "MySQL from DX NetOps app servers"
    from_port   = 3306
    to_port     = 3306
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  # Allow MySQL access from within the same security group (for migration tools)
  ingress {
    description = "MySQL self-referencing (migration / DBA tools)"
    from_port   = 3306
    to_port     = 3306
    protocol    = "tcp"
    self        = true
  }

  # No outbound restrictions — RDS needs outbound for enhanced monitoring
  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, {
    Name = "dx-netops-mysql-sg-${var.environment}"
  })

  lifecycle {
    create_before_destroy = true
  }
}

###############################################################################
# DB Parameter Group
#
# Tuned for DX NetOps workload characteristics:
#   - SRMDB performs heavy sequential reads for SLA report generation
#   - Event Manager does burst writes during network fault storms
#   - Portal DB has many short OLTP transactions (user sessions, dashboards)
#
# Key tuning rationale:
#   innodb_buffer_pool_size    = 75% of RAM (set at OS level via SSM, shown
#                                here as a guide; RDS uses DBInstanceClass)
#   innodb_log_file_size       = Large logs reduce checkpoint frequency,
#                                important during event storm bursts
#   max_connections            = Sized for Portal connection pool (200) +
#                                Performance Manager (50) + DBA headroom (50)
#   slow_query_log             = Essential for query tuning in NetOps workloads
#   long_query_time            = 2s threshold for slow query capture
#   binlog_format              = ROW required for reliable replication and
#                                DMS migrations between environments
###############################################################################

resource "aws_db_parameter_group" "mysql" {
  name        = "dx-netops-mysql8-${var.environment}"
  family      = "mysql8.0"
  description = "DX NetOps optimised MySQL 8.0 parameters (${var.environment})"

  # ── InnoDB Buffer Pool ──────────────────────────────────────────────────────
  parameter {
    name  = "innodb_buffer_pool_instances"
    value = "8"
    # One instance per GB of buffer pool — improves concurrency
  }

  parameter {
    name  = "innodb_log_file_size"
    value = "536870912" # 512 MB — reduces checkpoint frequency during event storms
  }

  parameter {
    name  = "innodb_flush_log_at_trx_commit"
    value = "2"
    # 2 = flush to OS buffer once/sec (vs per-commit) — safe for crash recovery
    # while reducing I/O during burst writes from Event Manager
    apply_method = "immediate"
  }

  parameter {
    name  = "innodb_io_capacity"
    value = "2000"
    # Sized for gp3 EBS with 3000 IOPS baseline; increase for io1
  }

  parameter {
    name  = "innodb_io_capacity_max"
    value = "4000"
    # Maximum IOPS InnoDB will use during flushing
  }

  # ── Connections ─────────────────────────────────────────────────────────────
  parameter {
    name  = "max_connections"
    value = "500"
    # Portal (200) + Perf Mgr (100) + Event Mgr (100) + DBA (100) headroom
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "wait_timeout"
    value = "300"
    # Kill idle connections after 5 min — prevents connection pool exhaustion
    apply_method = "immediate"
  }

  parameter {
    name  = "interactive_timeout"
    value = "300"
    apply_method = "immediate"
  }

  # ── Query Optimisation ──────────────────────────────────────────────────────
  parameter {
    name  = "slow_query_log"
    value = "1"
    apply_method = "immediate"
  }

  parameter {
    name  = "long_query_time"
    value = "2"
    # Log queries taking longer than 2 seconds — SRMDB report queries often
    # need tuning; this helps identify candidates
    apply_method = "immediate"
  }

  parameter {
    name  = "log_queries_not_using_indexes"
    value = "1"
    apply_method = "immediate"
  }

  parameter {
    name  = "performance_schema"
    value = "1"
    apply_method = "pending-reboot"
  }

  # ── Binary Logging & Replication ────────────────────────────────────────────
  parameter {
    name  = "binlog_format"
    value = "ROW"
    # Required for DMS-based cross-environment migrations and read replicas
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "expire_logs_days"
    value = "7"
    apply_method = "immediate"
  }

  # ── Character Set ───────────────────────────────────────────────────────────
  parameter {
    name  = "character_set_server"
    value = "utf8mb4"
    # Required for DX NetOps portal to store multi-byte device names
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "collation_server"
    value = "utf8mb4_unicode_ci"
    apply_method = "pending-reboot"
  }

  # ── Temporary Tables ─────────────────────────────────────────────────────────
  parameter {
    name  = "tmp_table_size"
    value = "67108864" # 64 MB
    apply_method = "immediate"
  }

  parameter {
    name  = "max_heap_table_size"
    value = "67108864" # 64 MB
    apply_method = "immediate"
  }

  tags = merge(var.tags, {
    Name = "dx-netops-mysql8-params-${var.environment}"
  })
}

###############################################################################
# IAM Role for Enhanced Monitoring
# Required to ship OS-level metrics (CPU steal, disk queue depth) to
# CloudWatch — critical for capacity planning of SRMDB workloads
###############################################################################

resource "aws_iam_role" "rds_monitoring" {
  name = "dx-netops-mysql-monitoring-${var.environment}"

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
# RDS MySQL Instance
###############################################################################

resource "aws_db_instance" "mysql" {
  # ── Identity ─────────────────────────────────────────────────────────────────
  identifier = "dx-netops-mysql-${var.environment}"
  db_name    = var.db_name

  # ── Engine ───────────────────────────────────────────────────────────────────
  engine               = "mysql"
  engine_version       = "8.0.35"
  instance_class       = var.instance_class
  parameter_group_name = aws_db_parameter_group.mysql.name
  option_group_name    = "default:mysql-8-0"

  # ── Storage ───────────────────────────────────────────────────────────────────
  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds_mysql.arn
  # gp3 provides 3000 IOPS / 125 MB/s throughput at no extra cost;
  # upgrade to io1 for SRMDB historical import workloads exceeding this.

  # ── Credentials ───────────────────────────────────────────────────────────────
  username = var.username
  password = var.password
  # Recommendation: rotate via AWS Secrets Manager rotation Lambda monthly

  # ── Network ───────────────────────────────────────────────────────────────────
  db_subnet_group_name   = aws_db_subnet_group.mysql.name
  vpc_security_group_ids = [aws_security_group.mysql.id]
  publicly_accessible    = false
  port                   = 3306

  # ── High Availability ─────────────────────────────────────────────────────────
  multi_az = var.multi_az
  # multi_az=true for prod: RDS maintains synchronous standby in another AZ.
  # Failover typically completes in 60-120s — acceptable for NetOps portal HA.

  # ── Backup ────────────────────────────────────────────────────────────────────
  backup_retention_period   = var.backup_retention_period
  backup_window             = var.backup_window
  delete_automated_backups  = false
  copy_tags_to_snapshot     = true

  # ── Maintenance ───────────────────────────────────────────────────────────────
  maintenance_window          = var.maintenance_window
  auto_minor_version_upgrade  = var.auto_minor_version_upgrade
  allow_major_version_upgrade = false

  # ── Monitoring ────────────────────────────────────────────────────────────────
  monitoring_interval             = var.enhanced_monitoring_interval
  monitoring_role_arn             = aws_iam_role.rds_monitoring.arn
  enabled_cloudwatch_logs_exports = ["error", "general", "slowquery", "audit"]
  performance_insights_enabled    = var.performance_insights_enabled
  performance_insights_kms_key_id = aws_kms_key.rds_mysql.arn
  performance_insights_retention_period = var.performance_insights_retention

  # ── Protection ────────────────────────────────────────────────────────────────
  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "dx-netops-mysql-${var.environment}-final-${formatdate("YYYYMMDD", timestamp())}"
  apply_immediately         = var.apply_immediately

  tags = merge(var.tags, {
    Name = "dx-netops-mysql-${var.environment}"
  })

  depends_on = [
    aws_db_subnet_group.mysql,
    aws_db_parameter_group.mysql,
    aws_iam_role_policy_attachment.rds_monitoring,
  ]
}

###############################################################################
# CloudWatch Alarms
# Critical alarms for DX NetOps database health — these feed into the
# CA Operations Intelligence / OpsManager alert pipeline.
###############################################################################

resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "dx-netops-mysql-${var.environment}-cpu-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "CPUUtilization"
  namespace           = "AWS/RDS"
  period              = 300
  statistic           = "Average"
  threshold           = 80
  alarm_description   = "DX NetOps MySQL CPU above 80% for 15 minutes — possible SRMDB report storm"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.mysql.id
  }

  alarm_actions = var.alarm_sns_arns
  ok_actions    = var.alarm_sns_arns
  tags          = var.tags
}

resource "aws_cloudwatch_metric_alarm" "storage_low" {
  alarm_name          = "dx-netops-mysql-${var.environment}-storage-low"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 2
  metric_name         = "FreeStorageSpace"
  namespace           = "AWS/RDS"
  period              = 300
  statistic           = "Average"
  threshold           = 10737418240 # 10 GB in bytes
  alarm_description   = "DX NetOps MySQL free storage below 10 GB — event data growth risk"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.mysql.id
  }

  alarm_actions = var.alarm_sns_arns
  ok_actions    = var.alarm_sns_arns
  tags          = var.tags
}

resource "aws_cloudwatch_metric_alarm" "connections_high" {
  alarm_name          = "dx-netops-mysql-${var.environment}-connections-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "DatabaseConnections"
  namespace           = "AWS/RDS"
  period              = 60
  statistic           = "Average"
  threshold           = 400
  alarm_description   = "DX NetOps MySQL connections above 400 — connection pool saturation risk"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.mysql.id
  }

  alarm_actions = var.alarm_sns_arns
  ok_actions    = var.alarm_sns_arns
  tags          = var.tags
}

resource "aws_cloudwatch_metric_alarm" "replication_lag" {
  count = var.multi_az ? 1 : 0

  alarm_name          = "dx-netops-mysql-${var.environment}-replica-lag"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "ReplicaLag"
  namespace           = "AWS/RDS"
  period              = 60
  statistic           = "Average"
  threshold           = 30
  alarm_description   = "DX NetOps MySQL replica lag > 30s — failover may result in data inconsistency"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.mysql.id
  }

  alarm_actions = var.alarm_sns_arns
  ok_actions    = var.alarm_sns_arns
  tags          = var.tags
}
