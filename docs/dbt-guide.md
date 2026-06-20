# dbt Guide — Analytics Data Transformation Layer

## Overview

dbt (Data Build Tool) provides the **analytics transformation layer** on top of DX NetOps databases. It enables:
- **Version-controlled SQL models** for network analytics
- **Automated testing** of data quality and integrity
- **Auto-generated documentation** with lineage graphs
- **Slim CI** — only rerun models affected by code changes

---

## Model Layers

```
models/
├── staging/        → Raw source data → cleaned, renamed, typed
│   ├── stg_netops_events.sql
│   ├── stg_network_flows.sql
│   └── stg_device_metrics.sql
│
├── intermediate/   → Business logic, aggregations (ephemeral)
│   └── int_aggregated_flows.sql
│
└── marts/          → Final analytics tables consumed by dashboards
    ├── mart_network_performance.sql
    └── mart_event_analytics.sql
```

**Materialization strategy:**
- `staging` → `view` (always fresh, low storage)
- `intermediate` → `ephemeral` (compiled inline, no table created)
- `marts` → `table` or `incremental` (pre-computed for dashboard performance)

---

## Quick Start

```bash
cd dbt

# Install dependencies
dbt deps

# Test connection
dbt debug

# Compile all models (no execution)
dbt compile

# Run all models
dbt run

# Run specific model
dbt run --select mart_network_performance

# Run model and all its upstream dependencies
dbt run --select +mart_network_performance

# Run only staging models
dbt run --select staging

# Run tests
dbt test

# Run tests for specific model
dbt test --select mart_event_analytics

# Generate and serve documentation
dbt docs generate
dbt docs serve  # Opens at http://localhost:8080

# Slim CI (only run changed models + downstream)
dbt run --select state:modified+
dbt test --select state:modified+
```

---

## Profile Configuration

Copy `profiles.yml.template` to `~/.dbt/profiles.yml`:

```yaml
dx_netops_analytics:
  target: dev
  outputs:
    dev:
      type: postgres
      host: localhost
      port: 5432
      user: dbt_dev
      password: "{{ env_var('DBT_POSTGRES_PASSWORD') }}"
      dbname: portal
      schema: dbt_dev_{{ env_var('DBT_USER', 'local') }}
      threads: 4

    prod:
      type: postgres
      host: prod-postgres.netops.local
      port: 5432
      user: dbt_prod
      password: "{{ env_var('DBT_PROD_PASSWORD') }}"
      dbname: portal
      schema: analytics
      threads: 8
```

---

## Incremental Models

For high-volume Vertica flow data, use incremental materialization:

```sql
-- models/marts/mart_network_performance.sql
{{
  config(
    materialized='incremental',
    unique_key='device_id || hour_bucket',
    on_schema_change='sync_all_columns'
  )
}}

SELECT
    device_id,
    DATE_TRUNC('hour', metric_time) AS hour_bucket,
    AVG(cpu_utilization)            AS avg_cpu,
    MAX(bandwidth_utilization)      AS peak_bandwidth
FROM {{ ref('stg_device_metrics') }}

{% if is_incremental() %}
  WHERE metric_time > (SELECT MAX(hour_bucket) FROM {{ this }})
{% endif %}

GROUP BY 1, 2
```

---

## Testing

Schema tests are defined in `tests/schema.yml`:

```yaml
models:
  - name: stg_netops_events
    columns:
      - name: event_id
        tests:
          - not_null
          - unique
      - name: severity
        tests:
          - not_null
          - accepted_values:
              values: [1, 2, 3, 4, 5]
      - name: device_id
        tests:
          - not_null
          - relationships:
              to: ref('stg_device_metrics')
              field: device_id
```

Custom tests using `dbt-expectations`:
```yaml
- name: avg_cpu
  tests:
    - dbt_expectations.expect_column_values_to_be_between:
        min_value: 0
        max_value: 100
```

---

## DX NetOps Analytics Models

| Model | Source | Description |
|---|---|---|
| `stg_netops_events` | MySQL `event_manager` | Cleaned event data with severity labels |
| `stg_network_flows` | Vertica `netops_flow` | Normalized flow records with parsed IPs |
| `stg_device_metrics` | Vertica `device_metrics` | Device KPIs with unit standardization |
| `int_aggregated_flows` | `stg_network_flows` | Hourly flow aggregates by device/protocol |
| `mart_network_performance` | Multiple | Device availability, utilization, error rates |
| `mart_event_analytics` | `stg_netops_events` | MTTR, alarm volumes, top offenders |

---

## CI/CD Integration

See `.github/workflows/dbt-ci.yml`:

1. `dbt deps` — Install packages
2. `dbt parse` — Validate model syntax (no DB required)
3. `dbt compile` — Compile all SQL
4. `dbt run --select state:modified+` — Slim CI (only changed + downstream)
5. `dbt test --select state:modified+` — Test changed models
6. Upload `target/manifest.json` as artifact for next run's slim CI
