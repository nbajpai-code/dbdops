# Terraform — DX NetOps Database Provisioning

This directory contains Terraform modules and environment configurations for
provisioning and managing all database infrastructure used by **Broadcom DX
NetOps**.  The three primary data stores are:

| Database | Role in DX NetOps | AWS Delivery |
|---|---|---|
| **MySQL 8.0** | Portal config, event management, SRMDB reporting | AWS RDS (managed) |
| **PostgreSQL 15** | Cloud-native portal services, containerised deployments | AWS RDS (managed) |
| **Vertica 23.x** | NetOps Flow analytics, columnar MPP, historical trending | EC2 self-managed cluster |

---

## Repository Layout

```
terraform/
├── README.md                   <- This file
├── backend.tf.template         <- S3 remote-state backend template
├── modules/
│   ├── mysql/
│   │   ├── main.tf
│   │   ├── variables.tf
│   │   └── outputs.tf
│   ├── postgresql/
│   │   ├── main.tf
│   │   ├── variables.tf
│   │   └── outputs.tf
│   └── vertica/
│       ├── main.tf
│       ├── variables.tf
│       └── outputs.tf
└── environments/
    ├── dev/
    │   ├── main.tf
    │   ├── terraform.tfvars
    │   └── backend.tf
    ├── staging/
    │   ├── main.tf
    │   ├── terraform.tfvars
    │   └── backend.tf
    └── prod/
        ├── main.tf
        ├── terraform.tfvars
        └── backend.tf
```

---

## Prerequisites

| Tool | Minimum Version |
|---|---|
| Terraform | 1.6.x |
| AWS CLI | 2.x (credentials configured) |
| AWS Provider | ~> 5.0 |

Credentials are expected via standard AWS environment variables or an AWS
profile. A least-privilege IAM policy is shipped in
`../iam/terraform-deployer-policy.json`.

---

## Module Usage

### MySQL Module

```hcl
module "dx_mysql" {
  source = "../../modules/mysql"

  environment           = "prod"
  db_name               = "srmdb"
  username              = "srmadmin"
  password              = var.mysql_password       # from vault / Secrets Manager
  instance_class        = "db.r6g.xlarge"
  allocated_storage     = 500
  max_allocated_storage = 1000
  multi_az              = true
  backup_retention      = 14
  subnet_ids            = module.vpc.private_subnet_ids
  vpc_id                = module.vpc.vpc_id

  tags = {
    Product     = "DX-NetOps"
    Component   = "MySQL"
    Environment = "prod"
  }
}
```

### PostgreSQL Module

```hcl
module "dx_postgres" {
  source = "../../modules/postgresql"

  environment       = "prod"
  db_name           = "netops_portal"
  username          = "portaladmin"
  password          = var.pg_password
  instance_class    = "db.r6g.large"
  allocated_storage = 200
  multi_az          = true
  backup_retention  = 14
  subnet_ids        = module.vpc.private_subnet_ids
  vpc_id            = module.vpc.vpc_id

  tags = {
    Product     = "DX-NetOps"
    Component   = "PostgreSQL"
    Environment = "prod"
  }
}
```

### Vertica Module

```hcl
module "dx_vertica" {
  source = "../../modules/vertica"

  cluster_name     = "netops-flow"
  node_count       = 3              # minimum for K-safety=1
  instance_type    = "r6i.4xlarge"
  data_volume_size = 2000           # GB per node — 90-day Flow retention
  subnet_id        = module.vpc.private_subnet_ids[0]
  vpc_id           = module.vpc.vpc_id
  key_name         = "dx-netops-ec2"
  vertica_license  = var.vertica_license_b64

  tags = {
    Product     = "DX-NetOps"
    Component   = "Vertica"
    Environment = "prod"
  }
}
```

---

## Deploying an Environment

```bash
# 1. Navigate to the desired environment
cd environments/dev

# 2. Initialise (pulls modules and configures remote state)
terraform init

# 3. Review the plan
terraform plan -var-file=terraform.tfvars -out=plan.tfplan

# 4. Apply
terraform apply plan.tfplan

# 5. Retrieve outputs for Ansible inventory generation
terraform output -json > ../../ansible/inventory/tf_outputs_dev.json
```

### Passing Sensitive Variables

Never commit passwords to VCS. Use one of:

```bash
# Option A: Terraform Cloud workspace variables (recommended for prod)
# Option B: Environment variables
export TF_VAR_mysql_password="$(aws secretsmanager get-secret-value \
  --secret-id dx/netops/mysql/prod \
  --query SecretString --output text | jq -r .password)"

# Option C: Interactive prompt (dev/staging only)
terraform apply -var="mysql_password=MySecretPass"
```

---

## Remote State

All environments store state in S3 with DynamoDB locking.

```
s3://dx-netops-tfstate-<account_id>/
  dev/mysql/terraform.tfstate
  dev/postgresql/terraform.tfstate
  staging/mysql/terraform.tfstate
  prod/mysql/terraform.tfstate
  prod/postgresql/terraform.tfstate
  prod/vertica/terraform.tfstate
```

DynamoDB table `dx-netops-tfstate-locks` is used for state locking.

---

## Tagging Strategy

Every resource is tagged with the mandatory set below.

| Tag | Example Value |
|---|---|
| Product | DX-NetOps |
| Component | MySQL / PostgreSQL / Vertica |
| Environment | dev / staging / prod |
| ManagedBy | Terraform |
| Owner | netops-dba-team |
| CostCenter | CC-12345 |

---

## Security Notes

- All RDS instances deployed in private subnets only (no public access).
- Encryption at rest enabled using AWS-managed KMS keys (aws/rds).
- Security groups follow least-privilege — only DX NetOps app subnets allowed.
- Enhanced Monitoring (60s) and Performance Insights enabled in production.
- Deletion protection ON for prod, OFF for dev/staging.

---

## Maintenance Windows

| Database | Maintenance Window | Backup Window |
|---|---|---|
| MySQL (prod) | Sun 04:00-05:00 UTC | 02:00-03:00 UTC |
| PostgreSQL (prod) | Sun 05:00-06:00 UTC | 03:00-04:00 UTC |
| Vertica nodes | Manual rolling patching | Daily EBS snapshot 01:00 UTC |
