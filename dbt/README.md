# dbt Analytics Layer — DX NetOps

This directory contains the **dbt (data build tool)** project for the Broadcom DX NetOps analytics layer. dbt transforms raw operational data from MySQL (SRMDB), Vertica (flow/metrics), and PostgreSQL (portal) into clean, well-tested analytical models consumed by Grafana dashboards, ServiceNow integrations, and ad-hoc reporting.

---

## Table of Contents

1. [Architecture Overview](#architecture-overview)
2. [Model Layers](#model-layers)
3. [Project Structure](#project-structure)
4. [Prerequisites](#prerequisites)
5. [Quick Start](#quick-start)
6. [Running Models](#running-models)
7. [Testing](#testing)
8. [Documentation](#documentation)
9. [CI/CD Integration](#cicd-integration)
10. [Naming Conventions](#naming-conventions)

---

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                     DX NetOps Data Sources                      │
├─────────────────┬─────────────────────┬────────────────────────┤
│   MySQL SRMDB   │   Vertica (Flow/     │  PostgreSQL (Portal)   │
│   (Events,      │   Metrics, NetFlow   │  (User config,         │
│   Alarms, NMS)  │   analytics)         │  Reports, Auth)        │
└────────┬────────┴──────────┬──────────┴──────────┬─────────────┘
         │                   │                      │
         └───────────────────┼──────────────────────┘
                             ▼
                    ┌─────────────────┐
                    │  dbt Staging    │  ← Raw → Cleaned
                    │  (views)        │
                    └────────┬────────┘
                             ▼
                    ┌─────────────────┐
                    │  dbt Intermediate│  ← Business logic
                    │  (ephemeral)    │
                    └────────┬────────┘
                             ▼
                    ┌─────────────────┐
                    │   dbt Marts     │  ← Analytical output
                    │   (tables)      │
                    └────────┬────────┘
                             ▼
               ┌─────────────────────────┐
               │  Consumers              │
               │  • Grafana Dashboards   │
               │  • ServiceNow Reports   │
               │  • Python Analytics     │
               │  • Splunk Lookups       │
               └─────────────────────────┘
```

---

## Model Layers

### 1. Staging (`models/staging/`) — Materialized as **Views**

Staging models are the first transformation layer. They:
- Source raw data from upstream systems (MySQL, Vertica, PostgreSQL)
- Rename columns to consistent snake_case conventions
- Cast data types explicitly (e.g., `VARCHAR` event timestamps → `TIMESTAMP`)
- Apply lightweight filtering (e.g., exclude test/internal events)
- Add metadata columns (`_source_system`, `_loaded_at`)
- **Never join** across sources — one staging model per source table

**Convention:** `stg_<source>_<entity>.sql`

```
stg_netops_events.sql      ← MySQL nm_event_actions
stg_network_flows.sql      ← Vertica dc_netflow_records
stg_device_metrics.sql     ← Vertica dc_device_metrics
stg_portal_users.sql       ← PostgreSQL portal_users
```

### 2. Intermediate (`models/intermediate/`) — Materialized as **Ephemeral**

Intermediate models contain complex business logic and cross-source joins. They:
- Join staging models across source systems
- Apply business rules (e.g., event severity mapping, SLA calculation)
- Aggregate time-series data (hourly/daily rollups)
- Are **ephemeral** (compiled as CTEs, not materialized) to avoid redundant storage in Vertica

**Convention:** `int_<entity>_<transformation>.sql`

```
int_aggregated_flows.sql          ← Hourly flow aggregation
int_device_availability.sql       ← Uptime calculation from events
int_alarm_enriched.sql            ← Alarms + device context
```

### 3. Marts (`models/marts/`) — Materialized as **Tables**

Mart models are the final, consumer-facing layer. They:
- Are pre-aggregated for query performance
- Match Grafana dashboard panel requirements exactly
- Include business KPIs (MTTR, availability %, utilization %)
- Are refreshed on a schedule (typically every 5–15 minutes via Airflow/cron)

**Convention:** `mart_<domain>_<subject>.sql`

```
mart_network_performance.sql      ← Per-device performance KPIs
mart_event_analytics.sql          ← Alarm volumes, MTTR, top offenders
mart_flow_summary.sql             ← Top talkers, protocol breakdown
mart_capacity_planning.sql        ← Trend-based capacity projections
```

---

## Project Structure

```
dbt/
├── README.md                    ← This file
├── dbt_project.yml              ← dbt project configuration
├── profiles.yml.template        ← Copy to ~/.dbt/profiles.yml
├── packages.yml                 ← dbt package dependencies
├── models/
│   ├── staging/
│   │   ├── stg_netops_events.sql
│   │   ├── stg_network_flows.sql
│   │   └── stg_device_metrics.sql
│   ├── intermediate/
│   │   └── int_aggregated_flows.sql
│   └── marts/
│       ├── mart_network_performance.sql
│       └── mart_event_analytics.sql
├── tests/
│   └── schema.yml               ← Data quality tests
├── macros/                      ← Custom Jinja macros
│   ├── generate_schema_name.sql
│   └── netops_utils.sql
├── snapshots/                   ← SCD Type 2 tracking
│   └── device_config_snapshot.sql
└── analyses/                    ← Ad-hoc analyses (not deployed)
    └── flow_anomaly_investigation.sql
```

---

## Prerequisites

| Requirement | Version | Notes |
|-------------|---------|-------|
| Python | ≥ 3.9 | Use pyenv or conda |
| dbt-core | ≥ 1.7 | `pip install dbt-core` |
| dbt-postgres | ≥ 1.7 | For PostgreSQL target |
| dbt-vertica | ≥ 1.7 | Community adapter |
| dbt-mysql | ≥ 1.7 | Community adapter |
| dbt-utils | ≥ 1.1 | See packages.yml |

### Installation

```bash
# Create virtual environment
python3 -m venv ~/.venvs/dbt-netops
source ~/.venvs/dbt-netops/bin/activate

# Install dbt with adapters
pip install dbt-core==1.7.* dbt-postgres==1.7.*

# For Vertica (community adapter)
pip install dbt-vertica

# Install project packages
cd /path/to/dbdops/dbt
dbt deps
```

### Configure Profile

```bash
# Copy template and edit with your credentials
cp profiles.yml.template ~/.dbt/profiles.yml
vim ~/.dbt/profiles.yml
```

---

## Quick Start

```bash
# Navigate to dbt project root
cd /path/to/dbdops/dbt

# Test database connection
dbt debug

# Run all models
dbt run

# Run only staging models
dbt run --select staging

# Run a specific model and its downstream dependencies
dbt run --select mart_network_performance+

# Run everything upstream of a model (its parents)
dbt run --select +mart_event_analytics
```

---

## Running Models

### By Layer

```bash
# Staging only (fast, views)
dbt run --select tag:staging

# Marts only (requires staging already exists)
dbt run --select tag:marts

# Full refresh (drop and recreate tables)
dbt run --full-refresh --select tag:marts
```

### By Target Environment

```bash
# Development (uses dev schema, safe to experiment)
dbt run --target dev

# Staging environment
dbt run --target staging

# Production (requires explicit approval in CI)
dbt run --target prod
```

### Scheduled Production Runs

Production runs are orchestrated by Ansible cron or Apache Airflow:

```bash
# Example cron entry (every 15 minutes for marts)
*/15 * * * * /opt/dbt/run-marts.sh >> /var/log/dbt/marts.log 2>&1

# Example Airflow DAG task
BashOperator(
    task_id='dbt_run_marts',
    bash_command='dbt run --select tag:marts --target prod',
    cwd='/opt/dbt/dx_netops_analytics'
)
```

---

## Testing

dbt tests validate data quality at every layer.

### Run All Tests

```bash
dbt test
```

### Run Tests by Layer

```bash
# Test staging models only
dbt test --select tag:staging

# Test a specific model
dbt test --select stg_netops_events
```

### Test Types Used

| Test | Description | Example |
|------|-------------|---------|
| `not_null` | Column has no NULL values | `event_id` is never null |
| `unique` | Column values are unique | `event_id` is unique per event |
| `accepted_values` | Column in allowed set | `severity` in ['P1','P2','P3','P4','P5'] |
| `relationships` | FK integrity across models | `device_id` exists in `stg_device_metrics` |
| `dbt_expectations.expect_column_values_to_be_between` | Range checks | `utilization_pct` between 0 and 100 |

### Custom Test Example

```sql
-- tests/assert_no_future_events.sql
-- Events should never have timestamps in the future
SELECT event_id
FROM {{ ref('stg_netops_events') }}
WHERE event_timestamp > CURRENT_TIMESTAMP
```

---

## Documentation

dbt generates a browseable data catalog from model descriptions in `schema.yml`.

```bash
# Generate docs
dbt docs generate

# Serve docs locally (http://localhost:8080)
dbt docs serve

# For production, upload to S3 or serve via Nginx
dbt docs generate && aws s3 sync ./target/docs/ s3://dx-netops-dbt-docs/
```

---

## CI/CD Integration

### GitHub Actions Example

```yaml
name: dbt CI
on: [pull_request]
jobs:
  dbt-test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v3
      - name: Install dbt
        run: pip install dbt-postgres==1.7.*
      - name: dbt deps
        run: dbt deps
        working-directory: dbt/
      - name: dbt test (staging only in CI)
        run: dbt test --select tag:staging --target ci
        working-directory: dbt/
```

---

## Naming Conventions

| Object | Convention | Example |
|--------|------------|---------|
| Staging models | `stg_<source>_<entity>` | `stg_netops_events` |
| Intermediate models | `int_<entity>_<verb>` | `int_flows_aggregated` |
| Mart models | `mart_<domain>_<subject>` | `mart_network_performance` |
| Columns | `snake_case` | `device_ip_address` |
| Boolean columns | `is_` or `has_` prefix | `is_active`, `has_alarm` |
| Timestamp columns | `_at` suffix | `created_at`, `resolved_at` |
| Date columns | `_date` suffix | `event_date` |
| Foreign keys | `<entity>_id` | `device_id`, `alarm_id` |

---

## Support

- **dbt Docs:** https://docs.getdbt.com
- **dbt-vertica adapter:** https://github.com/vertica/dbt-vertica
- **DX NetOps DB Team:** #dbdops-team (Slack)
- **On-call runbook:** `/docs/disaster-recovery.md`
