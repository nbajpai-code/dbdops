# Terraform Guide — Database Infrastructure Provisioning

## Overview

Terraform provisions and manages the cloud database infrastructure for DX NetOps environments:
- **MySQL RDS** (AWS RDS MySQL 8.0) — SRMDB, Event Manager
- **PostgreSQL RDS** (AWS RDS PostgreSQL 15) — Portal, OAuth
- **Vertica Cluster** (EC2-based, 3-5 nodes) — Flow analytics, performance metrics

---

## Module Structure

```
terraform/
├── modules/
│   ├── mysql/          # Reusable MySQL RDS module
│   ├── postgresql/     # Reusable PostgreSQL RDS module
│   └── vertica/        # Vertica EC2 cluster module
└── environments/
    ├── dev/            # Dev: small instances, no HA
    ├── staging/        # Staging: medium instances
    └── prod/           # Prod: large instances, Multi-AZ, encryption
```

---

## Quick Start

```bash
# 1. Configure AWS credentials
export AWS_PROFILE=dx-netops-dev
# or
export AWS_ACCESS_KEY_ID=...
export AWS_SECRET_ACCESS_KEY=...

# 2. Initialize backend
cd terraform/environments/dev
terraform init

# 3. Plan changes
terraform plan -var-file="terraform.tfvars"

# 4. Apply
terraform apply -var-file="terraform.tfvars"

# 5. Destroy (dev only!)
terraform destroy -var-file="terraform.tfvars"
```

---

## Environment Sizing Guide

| Component | Dev | Staging | Production |
|---|---|---|---|
| MySQL instance | `db.t3.medium` | `db.t3.large` | `db.r6g.xlarge` |
| MySQL storage | 20 GB | 100 GB | 500 GB |
| MySQL Multi-AZ | No | No | Yes |
| PostgreSQL instance | `db.t3.medium` | `db.t3.large` | `db.r6g.large` |
| Vertica nodes | 1 (single) | 3 (K-safe 1) | 5 (K-safe 2) |
| Vertica EBS/node | 200 GB | 1 TB | 4 TB |

---

## State Management

State is stored in S3 with DynamoDB locking:

```hcl
# backend.tf
terraform {
  backend "s3" {
    bucket         = "nbajpai-dx-netops-tfstate"
    key            = "dbdops/dev/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "terraform-state-lock"
  }
}
```

**Never commit `.tfstate` files** — they're in `.gitignore`.

---

## Secrets Management

Database passwords must never be in `terraform.tfvars`. Use:

```bash
# Option 1: AWS Secrets Manager (recommended for prod)
export TF_VAR_mysql_password=$(aws secretsmanager get-secret-value \
  --secret-id dx-netops/mysql/admin-password \
  --query SecretString --output text)

# Option 2: Environment variable
export TF_VAR_mysql_password="yourpassword"

# Option 3: AWS SSM Parameter Store
data "aws_ssm_parameter" "mysql_password" {
  name = "/dx-netops/prod/mysql/password"
  with_decryption = true
}
```

---

## CI/CD Integration

See `.github/workflows/terraform-db-provision.yml`:

1. **PR** → `terraform init` + `terraform plan` → Plan output posted as PR comment
2. **Merge to main** → `terraform apply` on dev (automatic)
3. **Staging/Prod** → Manual approval gate in GitHub Actions

---

## Drift Detection

The CI pipeline runs `terraform plan` on a schedule to detect drift between actual infrastructure and Terraform state. If drift is detected, a Slack alert is sent.

```bash
# Manual drift check
terraform plan -detailed-exitcode
# Exit 0: No changes
# Exit 1: Error
# Exit 2: Changes detected (drift)
```

---

## Vertica Notes

Vertica is not available as a managed service on AWS, so the Vertica module provisions EC2 instances:
- **Placement group** for low-latency inter-node communication
- **EBS gp3 volumes** optimized for Vertica's I/O patterns
- **Security group** opens ports 5433 (client), 4803 (spread), 5444 (agent)
- **K-safety**: Prod uses `KSAFE 2` (survives 2 node failures); Staging uses `KSAFE 1`

The user data script handles Vertica package installation; full DB creation must be done manually via Ansible after provisioning (`ansible/playbooks/vertica-cluster-setup.yml`).
