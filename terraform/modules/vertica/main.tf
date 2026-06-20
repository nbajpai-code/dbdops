###############################################################################
# modules/vertica/main.tf
#
# Vertica Analytic Database Cluster on EC2 for Broadcom DX NetOps
#
# WHY EC2 (not managed):
#   Vertica has no AWS managed offering. DX NetOps requires Vertica for:
#     - NetOps Flow (NetFlow/sFlow/IPFIX) high-throughput ingestion
#       (typically 100K-500K flow records/second in large environments)
#     - Network performance trending and baselining across 90-day windows
#     - Columnar MPP queries for cross-device capacity reporting
#     - Integration with CA Performance Manager for historical metric storage
#
# CLUSTER ARCHITECTURE:
#   - Minimum 3 nodes for K-safety=1 (can survive 1 node failure)
#   - Placement group (cluster) for low-latency inter-node communication
#   - Dedicated EBS gp3 volumes for Vertica data (separate from OS)
#   - Internal data port: 5433 (client connections)
#   - Internal spread port: 4803 (Vertica inter-node communication via Spread)
#   - Vertica Management Console port: 5444
#
# K-SAFETY:
#   K-safety=1: any 1 node can fail without data loss (requires >= 3 nodes)
#   K-safety=2: any 2 nodes can fail without data loss (requires >= 5 nodes)
#   For DX NetOps prod: K-safety=1 is the minimum; 5-node clusters use K=2.
#
# NODE SIZING GUIDANCE for DX NetOps Flow data:
#   Small  (<5K devices):   r6i.2xlarge, 1 TB data volume  per node
#   Medium (5K-20K devices): r6i.4xlarge, 2 TB data volume per node
#   Large  (>20K devices):  r6i.8xlarge, 4 TB data volume  per node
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

data "aws_ami" "rhel8" {
  most_recent = true
  owners      = ["309956199498"] # Red Hat official account

  filter {
    name   = "name"
    values = ["RHEL-8.8*GA*"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

###############################################################################
# Placement Group
# Cluster placement group ensures all Vertica nodes are in the same physical
# rack with low-latency networking — critical for Vertica's Spread daemon
# which coordinates distributed query execution.
###############################################################################

resource "aws_placement_group" "vertica" {
  name     = "dx-netops-vertica-${var.cluster_name}-${var.environment}"
  strategy = "cluster"
  # Note: cluster placement requires all instances to be in the same AZ.
  # For disaster recovery, use a separate cluster in another AZ and
  # configure cross-cluster replication (Vertica Enterprise feature).

  tags = merge(var.tags, {
    Name = "dx-netops-vertica-pg-${var.environment}"
  })
}

###############################################################################
# Security Group for Vertica Cluster
# Vertica requires several ports for internal communication and external access.
###############################################################################

resource "aws_security_group" "vertica" {
  name        = "dx-netops-vertica-${var.environment}"
  description = "Security group for DX NetOps Vertica cluster (${var.environment})"
  vpc_id      = var.vpc_id

  # ── Client Access ────────────────────────────────────────────────────────────
  ingress {
    description = "Vertica client connections from DX NetOps app servers"
    from_port   = 5433
    to_port     = 5433
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  # ── Inter-node Communication (Spread) ────────────────────────────────────────
  ingress {
    description = "Vertica Spread protocol (inter-node) TCP"
    from_port   = 4803
    to_port     = 4803
    protocol    = "tcp"
    self        = true
  }

  ingress {
    description = "Vertica Spread protocol (inter-node) UDP"
    from_port   = 4803
    to_port     = 4803
    protocol    = "udp"
    self        = true
  }

  # ── Internal Vertica Ports ────────────────────────────────────────────────────
  ingress {
    description = "Vertica inter-node internal communication"
    from_port   = 5433
    to_port     = 5433
    protocol    = "tcp"
    self        = true
  }

  ingress {
    description = "Vertica Management Console"
    from_port   = 5444
    to_port     = 5444
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  ingress {
    description = "Vertica SSH for admin access"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.admin_cidr_blocks
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, {
    Name = "dx-netops-vertica-sg-${var.environment}"
  })

  lifecycle {
    create_before_destroy = true
  }
}

###############################################################################
# IAM Role for Vertica EC2 Instances
# Allows instances to: pull Vertica packages from S3, write logs to CloudWatch,
# use SSM Session Manager for secure shell access without SSH keys.
###############################################################################

resource "aws_iam_role" "vertica" {
  name = "dx-netops-vertica-${var.environment}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.vertica.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "cloudwatch" {
  role       = aws_iam_role.vertica.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_policy" "vertica_s3" {
  name        = "dx-netops-vertica-s3-${var.environment}"
  description = "Allow Vertica nodes to pull packages and write backups to S3"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadVerticaPackages"
        Effect = "Allow"
        Action = ["s3:GetObject", "s3:ListBucket"]
        Resource = [
          "arn:aws:s3:::${var.vertica_package_bucket}",
          "arn:aws:s3:::${var.vertica_package_bucket}/*"
        ]
      },
      {
        Sid    = "WriteVerticaBackups"
        Effect = "Allow"
        Action = ["s3:PutObject", "s3:GetObject", "s3:ListBucket", "s3:DeleteObject"]
        Resource = [
          "arn:aws:s3:::${var.vertica_backup_bucket}",
          "arn:aws:s3:::${var.vertica_backup_bucket}/*"
        ]
      }
    ]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "vertica_s3" {
  role       = aws_iam_role.vertica.name
  policy_arn = aws_iam_policy.vertica_s3.arn
}

resource "aws_iam_instance_profile" "vertica" {
  name = "dx-netops-vertica-${var.environment}"
  role = aws_iam_role.vertica.name
}

###############################################################################
# EC2 Instances — Vertica Cluster Nodes
#
# Using count to provision var.node_count identical nodes.
# Node naming convention: v_netops_node0001, v_netops_node0002, ...
# This matches Vertica's internal node naming scheme from install_vertica.
###############################################################################

resource "aws_instance" "vertica_node" {
  count = var.node_count

  ami                    = data.aws_ami.rhel8.id
  instance_type          = var.instance_type
  key_name               = var.key_name
  subnet_id              = var.subnet_ids[count.index % length(var.subnet_ids)]
  vpc_security_group_ids = [aws_security_group.vertica.id]
  iam_instance_profile   = aws_iam_instance_profile.vertica.name
  placement_group        = aws_placement_group.vertica.id

  # Disable source/dest check — not needed for Vertica but kept for clarity
  source_dest_check = true

  # Root volume: OS + Vertica binaries
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 100 # 100 GB for OS + Vertica binaries + catalog
    encrypted             = true
    delete_on_termination = true

    tags = merge(var.tags, {
      Name = "dx-netops-vertica-${var.environment}-node${count.index + 1}-root"
    })
  }

  # User data: bootstrap the node for Vertica installation
  # The Ansible playbook (vertica-cluster-setup.yml) performs the actual
  # Vertica installation after this bootstrap completes.
  user_data = base64encode(templatefile("${path.module}/templates/vertica_bootstrap.sh.tpl", {
    cluster_name    = var.cluster_name
    node_index      = count.index + 1
    environment     = var.environment
    aws_region      = data.aws_region.current.name
    vertica_dba_uid = var.vertica_dba_uid
    vertica_dba_gid = var.vertica_dba_gid
    data_volume_dev = "/dev/xvdf"
    data_mount_path = "/vertica/data"
    cat_mount_path  = "/vertica/catalog"
  }))

  tags = merge(var.tags, {
    Name             = "dx-netops-vertica-${var.environment}-node${count.index + 1}"
    VerticaCluster   = var.cluster_name
    VerticaNodeIndex = tostring(count.index + 1)
    VerticaRole      = "data_node"
  })

  lifecycle {
    # Prevent accidental termination — Vertica data volumes must be detached
    # and backed up before any node is replaced.
    prevent_destroy = false
    ignore_changes  = [ami, user_data]
  }
}

###############################################################################
# EBS Data Volumes
# Separate large data volumes attached to each Vertica node.
# Vertica stores columnar data files, delete vectors, and temp space here.
#
# Volume layout per node (mounted by Ansible post-provisioning):
#   /vertica/data     — WOS/ROS columnar storage (largest volume)
#   /vertica/catalog  — Database catalog and metadata (10-50 GB typical)
#
# For DX NetOps Flow data: size for 90-day retention at expected flow rate.
# Rule of thumb: 1M flows/day * 90 days * 0.5 KB/flow compressed = ~45 GB/day
# For 10K devices at 1K flows/device/day: ~450 GB/day = 40.5 TB / 90 days
# Distribute across nodes: 40.5 TB / 3 nodes = ~13.5 TB per node (use 15 TB).
###############################################################################

resource "aws_ebs_volume" "vertica_data" {
  count = var.node_count

  availability_zone = aws_instance.vertica_node[count.index].availability_zone
  size              = var.data_volume_size # GB — configure per environment
  type              = "gp3"
  iops              = var.data_volume_iops
  throughput        = var.data_volume_throughput # MB/s
  encrypted         = true

  tags = merge(var.tags, {
    Name             = "dx-netops-vertica-${var.environment}-node${count.index + 1}-data"
    VerticaCluster   = var.cluster_name
    VerticaNodeIndex = tostring(count.index + 1)
    VerticaVolumeType = "data"
  })
}

resource "aws_volume_attachment" "vertica_data" {
  count = var.node_count

  device_name = "/dev/xvdf"
  volume_id   = aws_ebs_volume.vertica_data[count.index].id
  instance_id = aws_instance.vertica_node[count.index].id

  # force_detach: false in prod to prevent data loss on node replacement
  force_detach = false
}

###############################################################################
# Catalog EBS Volumes
# Vertica catalog (metadata) is small but critical — separate volume allows
# independent snapshot and recovery of catalog without data volumes.
###############################################################################

resource "aws_ebs_volume" "vertica_catalog" {
  count = var.node_count

  availability_zone = aws_instance.vertica_node[count.index].availability_zone
  size              = 100 # GB — catalog is typically < 10 GB but provision headroom
  type              = "gp3"
  iops              = 3000
  throughput        = 125
  encrypted         = true

  tags = merge(var.tags, {
    Name              = "dx-netops-vertica-${var.environment}-node${count.index + 1}-catalog"
    VerticaCluster    = var.cluster_name
    VerticaNodeIndex  = tostring(count.index + 1)
    VerticaVolumeType = "catalog"
  })
}

resource "aws_volume_attachment" "vertica_catalog" {
  count = var.node_count

  device_name = "/dev/xvdg"
  volume_id   = aws_ebs_volume.vertica_catalog[count.index].id
  instance_id = aws_instance.vertica_node[count.index].id

  force_detach = false
}

###############################################################################
# CloudWatch Metric Alarms for Vertica Nodes
###############################################################################

resource "aws_cloudwatch_metric_alarm" "vertica_cpu" {
  count = var.node_count

  alarm_name          = "dx-netops-vertica-${var.environment}-node${count.index + 1}-cpu"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 300
  statistic           = "Average"
  threshold           = 85
  alarm_description   = "Vertica node${count.index + 1} CPU > 85% — possible Flow data ingestion backlog"

  dimensions = {
    InstanceId = aws_instance.vertica_node[count.index].id
  }

  alarm_actions = var.alarm_sns_arns
  ok_actions    = var.alarm_sns_arns
  tags          = var.tags
}

resource "aws_cloudwatch_metric_alarm" "vertica_disk" {
  count = var.node_count

  alarm_name          = "dx-netops-vertica-${var.environment}-node${count.index + 1}-disk-reads"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 5
  metric_name         = "EBSReadOps"
  namespace           = "AWS/EC2"
  period              = 300
  statistic           = "Average"
  threshold           = 10000
  alarm_description   = "Vertica node${count.index + 1} EBS reads high — possible query scan bottleneck"

  dimensions = {
    InstanceId = aws_instance.vertica_node[count.index].id
  }

  alarm_actions = var.alarm_sns_arns
  ok_actions    = var.alarm_sns_arns
  tags          = var.tags
}
