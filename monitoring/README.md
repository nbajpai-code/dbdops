# Monitoring — DX NetOps Database Observability

## Overview

This directory contains the observability stack for DX NetOps databases using **Prometheus** (metrics collection) and **Grafana** (visualization).

## Quick Start

```bash
# Start from the full-stack Docker Compose
cd ../docker/full-stack
docker compose up -d

# Access:
# Prometheus:  http://localhost:9090
# Grafana:     http://localhost:3000  (admin/admin)
```

## Components

| Component | Purpose | Port |
|---|---|---|
| Prometheus | Scrapes metrics from exporters | 9090 |
| mysql-exporter | Exposes MySQL metrics | 9104 |
| postgres-exporter | Exposes PostgreSQL metrics | 9187 |
| Grafana | Dashboard visualization | 3000 |

## Alert Rules

| Rule File | Covers |
|---|---|
| `prometheus/alerts/mysql-alerts.yml` | MySQL down, high connections, slow queries, replication lag, disk space |
| `prometheus/alerts/postgres-alerts.yml` | PostgreSQL down, connections, replication lag, long queries, bloat |

## Grafana Dashboards

Pre-built dashboards in `grafana/dashboards/`:
- **MySQL Dashboard** — Connections, QPS, buffer pool, replication lag, slow queries
- **PostgreSQL Dashboard** — Connections, cache hit ratio, vacuum stats, transaction rate

## Production Setup

For production, use a managed Prometheus (e.g., AWS Managed Prometheus) or self-hosted with remote write:

```yaml
# prometheus.yml
remote_write:
  - url: https://aps-workspaces.us-east-1.amazonaws.com/workspaces/<workspace-id>/api/v1/remote_write
    sigv4:
      region: us-east-1
```
