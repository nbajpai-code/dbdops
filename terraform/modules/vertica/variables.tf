###############################################################################
# modules/vertica/variables.tf
#
# Input variables for the DX NetOps Vertica EC2 cluster module.
###############################################################################

variable "environment" {
  description = "Deployment environment (dev, staging, prod)."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "cluster_name" {
  description = "Logical name for the Vertica cluster (e.g., 'netops-flow'). Used in resource names."
  type        = string
  default     = "netops-flow"
}

variable "node_count" {
  description = <<-EOT
    Number of Vertica nodes to provision.
    K-safety requirements:
      K-safety=1 (survive 1 failure): minimum 3 nodes
      K-safety=2 (survive 2 failures): minimum 5 nodes
    DX NetOps prod recommendation: 3 nodes (K=1) or 5 nodes (K=2)
    Note: Vertica requires an odd number of nodes or uses spread for quorum.
  EOT
  type        = number
  default     = 3

  validation {
    condition     = var.node_count >= 3
    error_message = "Vertica requires at least 3 nodes for K-safety=1."
  }
}

variable "instance_type" {
  description = <<-EOT
    EC2 instance type for Vertica nodes. Vertica is memory and I/O intensive.
    Recommended for DX NetOps Flow:
      dev/small :  r6i.2xlarge  (8 vCPU, 64 GB RAM)
      staging   :  r6i.4xlarge  (16 vCPU, 128 GB RAM)
      prod/medium: r6i.4xlarge  (16 vCPU, 128 GB RAM)
      prod/large:  r6i.8xlarge  (32 vCPU, 256 GB RAM)
    Use r6i (Intel) or r6a (AMD) over r5 — better EBS bandwidth.
  EOT
  type        = string
  default     = "r6i.4xlarge"
}

variable "key_name" {
  description = "EC2 Key Pair name for SSH access. Set to empty string to use SSM Session Manager only."
  type        = string
  default     = ""
}

variable "vpc_id" {
  description = "VPC ID where Vertica nodes will be deployed."
  type        = string
}

variable "subnet_ids" {
  description = <<-EOT
    List of private subnet IDs for Vertica nodes.
    For cluster placement group: all subnets must be in the same AZ.
    Provide multiple subnets only if node_count > 1 AND you want nodes spread
    across AZs (requires separate placement groups per AZ).
  EOT
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to connect to Vertica on port 5433 (e.g., app server subnets)."
  type        = list(string)
  default     = []
}

variable "admin_cidr_blocks" {
  description = "CIDR blocks allowed SSH access to Vertica nodes (typically VPN/bastion subnets)."
  type        = list(string)
  default     = []
}

# ── Storage ───────────────────────────────────────────────────────────────────

variable "data_volume_size" {
  description = <<-EOT
    Size of EBS data volume per node in GB.
    DX NetOps Flow data sizing (per node, 3-node cluster):
      dev     :  500 GB  (30-day test data)
      staging : 1000 GB  (60-day retention)
      prod    : 2000 GB+ (90-day retention, 5K-20K device environments)
    Use 'vertica -T' to forecast growth based on your flow rate.
  EOT
  type        = number
  default     = 500

  validation {
    condition     = var.data_volume_size >= 100
    error_message = "data_volume_size must be at least 100 GB."
  }
}

variable "data_volume_iops" {
  description = <<-EOT
    IOPS for gp3 EBS data volumes (3000-16000).
    Vertica performs many random reads during query execution.
    Recommendation: 6000 IOPS for medium deployments, 12000 for large.
  EOT
  type        = number
  default     = 6000

  validation {
    condition     = var.data_volume_iops >= 3000 && var.data_volume_iops <= 16000
    error_message = "data_volume_iops must be between 3000 and 16000 for gp3."
  }
}

variable "data_volume_throughput" {
  description = "Throughput for gp3 EBS data volumes in MB/s (125-1000)."
  type        = number
  default     = 500

  validation {
    condition     = var.data_volume_throughput >= 125 && var.data_volume_throughput <= 1000
    error_message = "data_volume_throughput must be between 125 and 1000 MB/s for gp3."
  }
}

# ── Vertica Configuration ─────────────────────────────────────────────────────

variable "vertica_package_bucket" {
  description = "S3 bucket name containing the Vertica RPM package for installation."
  type        = string
}

variable "vertica_backup_bucket" {
  description = "S3 bucket name for Vertica database backups (vbr.py destination)."
  type        = string
}

variable "vertica_dba_uid" {
  description = "UID of the dbadmin OS user created by Vertica installer."
  type        = number
  default     = 1000
}

variable "vertica_dba_gid" {
  description = "GID of the verticadba OS group created by Vertica installer."
  type        = number
  default     = 1000
}

# ── Alerting ──────────────────────────────────────────────────────────────────

variable "alarm_sns_arns" {
  description = "List of SNS topic ARNs for CloudWatch alarms."
  type        = list(string)
  default     = []
}

# ── Tags ──────────────────────────────────────────────────────────────────────

variable "tags" {
  description = "Map of tags applied to all Vertica resources."
  type        = map(string)
  default     = {}
}
