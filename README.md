# 🗄️ dbdops — Database DevOps Resources

> **Comprehensive Database DevOps toolkit for Broadcom DX NetOps and enterprise network operations platforms.** Covers schema migrations, infrastructure provisioning, configuration management, data transformation, CI/CD, and observability.

[![Static Validation](https://github.com/nbajpai-code/dbdops/actions/workflows/validate-static.yml/badge.svg)](https://github.com/nbajpai-code/dbdops/actions/workflows/validate-static.yml)
[![Liquibase CI](https://github.com/nbajpai-code/dbdops/actions/workflows/liquibase-ci.yml/badge.svg)](https://github.com/nbajpai-code/dbdops/actions/workflows/liquibase-ci.yml)
[![Flyway CI](https://github.com/nbajpai-code/dbdops/actions/workflows/flyway-ci.yml/badge.svg)](https://github.com/nbajpai-code/dbdops/actions/workflows/flyway-ci.yml)
[![Terraform](https://github.com/nbajpai-code/dbdops/actions/workflows/terraform-db-provision.yml/badge.svg)](https://github.com/nbajpai-code/dbdops/actions/workflows/terraform-db-provision.yml)
[![dbt CI](https://github.com/nbajpai-code/dbdops/actions/workflows/dbt-ci.yml/badge.svg)](https://github.com/nbajpai-code/dbdops/actions/workflows/dbt-ci.yml)

---

## 📖 Overview

**Broadcom DX NetOps** uses a multi-database architecture:

| Database | Role in DX NetOps | Key Component |
|---|---|---|
| **MySQL 8.0** | SRMDB reporting, Event Manager, Portal config, Device Manager | `srmdb`, `event_manager` schemas |
| **Vertica** | High-performance analytics, NetOps Flow data (MPP columnar) | NetOps Flow, Performance Metrics |
| **PostgreSQL 15** | Cloud-native Portal, OAuth/SSO, User Management | Portal, API Gateway |
| **SpectroSERVER** | Live network topology model (proprietary) | Fault / Inventory |

This repository provides **everything a Database DevOps engineer needs** to manage, automate, and observe these databases.

---

## 🗂️ Repository Structure

```
dbdops/
├── .github/workflows/          # CI/CD pipelines (GitHub Actions)
│   ├── liquibase-ci.yml        # Liquibase validate → test → deploy
│   ├── flyway-ci.yml           # Flyway validate → migrate per env
│   ├── terraform-db-provision.yml  # Infra plan on PR, apply on merge
│   ├── dbt-ci.yml              # dbt parse, test, slim CI
│   └── db-health-check.yml     # Scheduled DB health checks
│
├── liquibase/                  # Schema migrations (primary tool)
│   ├── changelog/
│   │   ├── mysql/              # SRMDB + Event Manager changesets
│   │   ├── postgresql/         # Portal + User Management changesets
│   │   └── vertica/            # Flow analytics + metrics changesets
│   └── docker-compose.yml      # Local dev environment
│
├── flyway/                     # SQL-first alternative migrations
│   ├── mysql/                  # Versioned + repeatable SQL scripts
│   └── postgresql/             # Portal schema migrations
│
├── terraform/                  # Infrastructure provisioning (IaC)
│   ├── modules/
│   │   ├── mysql/              # AWS RDS MySQL module
│   │   ├── postgresql/         # AWS RDS PostgreSQL module
│   │   └── vertica/            # Vertica EC2 cluster module
│   └── environments/
│       ├── dev/                # Dev environment config
│       ├── staging/            # Staging environment config
│       └── prod/               # Production environment config
│
├── ansible/                    # Configuration management + DX NetOps automation
│   ├── playbooks/              # mysql-setup, postgres-setup, vertica-cluster, backup, health-check
│   ├── roles/                  # Reusable roles for each database
│   └── inventory/              # Dev and prod inventories
│
├── dbt/                        # Data transformation (Analytics layer)
│   └── models/
│       ├── staging/            # Raw → clean models (events, flows, metrics)
│       ├── intermediate/       # Aggregation logic
│       └── marts/              # Business-ready analytics tables
│
├── docker/                     # Local development environments
│   ├── mysql/                  # MySQL + Adminer
│   ├── postgresql/             # PostgreSQL + pgAdmin
│   └── full-stack/             # All DBs + Prometheus + Grafana
│
├── scripts/                    # Operational shell scripts
│   ├── mysql/                  # health-check, backup, restore
│   ├── postgresql/             # health-check, backup, restore
│   └── vertica/                # health-check, admintools-wrapper
│
├── monitoring/                 # Observability stack
│   ├── prometheus/             # Scrape configs + alerting rules
│   └── grafana/dashboards/     # Pre-built dashboards (MySQL, PostgreSQL)
│
├── docs/                       # Reference documentation
│   ├── architecture.md         # DX NetOps DB architecture + data flows
│   ├── dx-netops-db-overview.md # Deep-dive per database
│   ├── disaster-recovery.md    # DR runbooks
│   └── *-guide.md              # Per-tool deep-dive guides
│
└── examples/                   # End-to-end scenario walkthroughs
    ├── zero-downtime-migration/ # Expand/Contract pattern
    ├── multi-env-rollout/       # Dev → Staging → Prod promotion
    └── vertica-performance-tuning/ # Vertica optimization guide
```

---

## 🚀 Quick Start

### Prerequisites

| Tool | Version | Install |
|---|---|---|
| Java | 11+ | [adoptium.net](https://adoptium.net) |
| Liquibase | 4.27+ | [liquibase.org](https://www.liquibase.org/download) |
| Flyway | 10+ | [flywaydb.org](https://flywaydb.org/download) |
| Terraform | 1.7+ | [terraform.io](https://developer.hashicorp.com/terraform/install) |
| Ansible | 2.15+ | `pip install ansible` |
| dbt | 1.7+ | `pip install dbt-postgres dbt-vertica` |
| Docker | 24+ | [docker.com](https://docker.com) |
| gh CLI | 2.40+ | [cli.github.com](https://cli.github.com) |

### 1️⃣ Start Local Dev Environment (All Databases)

```bash
cd docker/full-stack
cp .env.example .env          # Edit credentials
docker compose up -d
# MySQL:      localhost:3306
# PostgreSQL: localhost:5432
# Grafana:    http://localhost:3000  (admin/admin)
# Prometheus: http://localhost:9090
# Adminer:    http://localhost:8080
# pgAdmin:    http://localhost:5050
```

### 2️⃣ Run Liquibase Migrations (MySQL)

```bash
cd liquibase
cp liquibase-mysql.properties liquibase.properties
# Edit connection details

# Validate changelogs
liquibase validate

# Preview what will be applied
liquibase status --verbose

# Apply all pending changes
liquibase update

# Rollback last 3 changesets
liquibase rollbackCount 3

# Tag current state
liquibase tag v1.0.0
```

### 3️⃣ Run Flyway Migrations (MySQL)

```bash
cd flyway/mysql
cp ../../flyway/flyway.conf.template flyway.conf
# Edit connection details

flyway info      # Show migration status
flyway validate  # Validate applied vs. pending
flyway migrate   # Apply pending migrations
flyway repair    # Repair checksum mismatches
```

### 4️⃣ Provision Infrastructure (Terraform)

```bash
cd terraform/environments/dev
terraform init
terraform plan    # Preview changes
terraform apply   # Apply (requires confirmation)
```

### 5️⃣ Configure Database Servers (Ansible)

```bash
cd ansible
# Setup MySQL
ansible-playbook playbooks/mysql-setup.yml -i inventory/dev.ini --ask-vault-pass

# Run health check across all databases
ansible-playbook playbooks/db-health-check.yml -i inventory/dev.ini
```

### 6️⃣ Run dbt Transformations

```bash
cd dbt
cp profiles.yml.template ~/.dbt/profiles.yml  # Edit credentials
dbt deps           # Install packages
dbt debug          # Test connection
dbt run            # Run all models
dbt test           # Run all tests
dbt docs generate && dbt docs serve  # View lineage docs
```

---

## 🛠️ Technology Stack

| Category | Tool | Version | Purpose |
|---|---|---|---|
| Schema Migration | **Liquibase** | 4.27+ | Primary migration tool (XML/SQL changelogs, rollback) |
| Schema Migration | **Flyway** | 10+ | SQL-first alternative migrations |
| IaC | **Terraform** | 1.7+ | Cloud database provisioning (AWS RDS, EC2 Vertica) |
| Config Mgmt | **Ansible** | 2.15+ | DB server configuration, automation (DX NetOps style) |
| Data Transform | **dbt** | 1.7+ | Analytics models on PostgreSQL/Vertica |
| CI/CD | **GitHub Actions** | latest | Automated validate → test → deploy pipelines |
| Containers | **Docker Compose** | v2 | Local development environments |
| Monitoring | **Prometheus** | 2.50+ | Metrics collection from MySQL/PostgreSQL exporters |
| Dashboards | **Grafana** | 10+ | Pre-built DB performance dashboards |
| Databases | **MySQL 8.0** | 8.0+ | SRMDB, Event Manager, Portal config |
| Databases | **PostgreSQL** | 15+ | Portal, OAuth/SSO, cloud-native deployments |
| Databases | **Vertica** | 23+ | NetOps Flow analytics, performance metrics |

---

## 🔄 CI/CD Pipeline Overview

```
PR Created
    │
    ├─► Liquibase validate (all changelogs)
    ├─► Flyway validate
    ├─► Terraform plan (comment on PR)
    └─► dbt parse + slim CI test
            │
        Merge to main
            │
            ├─► Liquibase update → DEV (automatic)
            ├─► Terraform apply → DEV (automatic)
            │
        Manual Approval Gate
            │
            ├─► Liquibase update → STAGING
            ├─► Terraform apply → STAGING
            │
        Manual Approval Gate (prod)
            │
            └─► Liquibase update → PROD (with tag + rollback ready)
```

---

## 📚 Documentation

| Guide | Description |
|---|---|
| [Architecture](docs/architecture.md) | DX NetOps database architecture, data flows, integration map |
| [DX NetOps DB Overview](docs/dx-netops-db-overview.md) | Deep-dive: MySQL SRMDB, Vertica Flow, PostgreSQL Portal |
| [Liquibase Guide](docs/liquibase-guide.md) | Changelogs, contexts, labels, rollback, best practices |
| [Flyway Guide](docs/flyway-guide.md) | SQL-first migrations, versioning, repair |
| [Terraform Guide](docs/terraform-guide.md) | Module usage, state management, environments |
| [Ansible Guide](docs/ansible-guide.md) | Playbook usage, vault, inventory management |
| [dbt Guide](docs/dbt-guide.md) | Model layers, testing, documentation |
| [Disaster Recovery](docs/disaster-recovery.md) | RTO/RPO, backup strategy, failover runbooks |

---

## 🌟 Key Examples

| Example | Description |
|---|---|
| [Zero-Downtime Migration](examples/zero-downtime-migration/) | Expand/Contract pattern for schema changes without downtime |
| [Multi-Env Rollout](examples/multi-env-rollout/) | Safe promotion of changes across dev → staging → prod |
| [Vertica Performance Tuning](examples/vertica-performance-tuning/) | Projection design, segmentation, flow analytics optimization |

---

## 🤝 Contributing

1. Fork the repository
2. Create a feature branch: `git checkout -b feature/my-migration`
3. Write your changeset/migration following conventions in each tool's README
4. Test locally using Docker Compose
5. Open a PR — CI will automatically validate and test your changes

### Naming Conventions

**Liquibase changesets:**
```
id: YYYY-MM-DD-NNN-description (e.g., 2024-01-15-001-create-device-table)
author: your-github-username
```

**Flyway scripts:**
```
Versioned:   V{version}__{description}.sql  (e.g., V1.2__Add_alarm_index.sql)
Repeatable:  R__{description}.sql           (e.g., R__Create_dashboard_views.sql)
```

**Terraform:**
```
environments/{env}/main.tf    — module calls
modules/{db}/                 — reusable module code
```

---

## 📄 License

MIT License — see [LICENSE](LICENSE) for details.

---

> Built for Broadcom DX NetOps teams and database DevOps practitioners. All scripts and configurations are production-inspired and environment-tested.
