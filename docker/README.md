# Docker — DX NetOps Local Development Environments

## Environments

| Directory | Purpose | Services |
|---|---|---|
| `mysql/` | MySQL-only dev environment | MySQL 8.0 + Adminer |
| `postgresql/` | PostgreSQL-only dev environment | PostgreSQL 15 + pgAdmin |
| `full-stack/` | **Complete DX NetOps stack** | All DBs + Prometheus + Grafana |

## Quick Start — Full Stack (Recommended)

```bash
cd full-stack
cp .env.example .env      # Edit passwords if needed
docker compose up -d

# Services:
# MySQL:       localhost:3306
# PostgreSQL:  localhost:5432
# Adminer:     http://localhost:8080  (MySQL/PG web UI)
# pgAdmin 4:   http://localhost:5050
# Prometheus:  http://localhost:9090
# Grafana:     http://localhost:3000  (admin/admin)
```

## Quick Start — MySQL Only

```bash
cd mysql
docker compose up -d

# MySQL: localhost:3306 (root/rootpassword)
# Adminer: http://localhost:8080
```

## Quick Start — PostgreSQL Only

```bash
cd postgresql
docker compose up -d

# PostgreSQL: localhost:5432 (portal_admin/portal_pass123)
# pgAdmin: http://localhost:5050
```

## Running Liquibase Against Local Docker

```bash
# From the liquibase/ directory:
docker compose --profile migrate up liquibase-mysql
docker compose --profile migrate up liquibase-postgres
```

## Teardown

```bash
docker compose down        # Stop services (keep volumes)
docker compose down -v     # Stop services + delete volumes (full reset)
```
