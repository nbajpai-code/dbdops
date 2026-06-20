# Scripts Guide — DX NetOps Database Operations

This directory contains operational shell scripts for managing, monitoring, and maintaining the Broadcom DX NetOps database infrastructure (MySQL SRMDB, PostgreSQL Portal, and Vertica analytics cluster).

---

## Directory Structure

```
scripts/
├── README.md                    ← This file
├── mysql/
│   ├── health-check.sh          ← MySQL health check with JSON output
│   ├── backup.sh                ← mysqldump with compression + S3 upload
│   └── restore.sh               ← Restore with safety prompts
├── postgresql/
│   ├── health-check.sh          ← PostgreSQL health check (pg_stat_*)
│   ├── backup.sh                ← pg_dump/pg_basebackup with WAL-G option
│   └── restore.sh               ← PostgreSQL restore script
└── vertica/
    ├── health-check.sh          ← Vertica cluster health via vsql
    └── admintools-wrapper.sh    ← Wrapper for common admintools operations
```

---

## Prerequisites

| Tool | Purpose | Install |
|------|---------|---------|
| `mysql` / `mysqldump` | MySQL CLI | `brew install mysql-client` |
| `psql` / `pg_dump` | PostgreSQL CLI | `brew install postgresql` |
| `vsql` | Vertica CLI | From Vertica client package |
| `jq` | JSON formatting | `brew install jq` |
| `aws` | S3 backup upload | `brew install awscli` |
| `admintools` | Vertica cluster management | Installed with Vertica server |

---

## Environment Variables

All scripts read credentials from environment variables. Never hardcode passwords.

```bash
# MySQL SRMDB
export MYSQL_HOST=mysql.dx-netops.internal
export MYSQL_PORT=3306
export MYSQL_USER=dba_ops
export MYSQL_PASSWORD=$(vault kv get -field=password secret/netops/mysql)
export MYSQL_DATABASES="srmdb portal_db netops_config"

# PostgreSQL Portal
export PG_HOST=pg.dx-netops.internal
export PG_PORT=5432
export PG_USER=dba_ops
export PG_PASSWORD=$(vault kv get -field=password secret/netops/postgresql)
export PG_DATABASE=netops_portal

# Vertica
export VERTICA_HOST=vertica.dx-netops.internal
export VERTICA_PORT=5433
export VERTICA_USER=dbadmin
export VERTICA_PASSWORD=$(vault kv get -field=password secret/netops/vertica)
export VERTICA_DATABASE=netops_analytics

# S3 Backup Bucket
export BACKUP_S3_BUCKET=s3://dx-netops-backups
export AWS_REGION=us-east-1

# Backup retention
export BACKUP_RETENTION_DAYS=7
```

Set these in `/etc/profile.d/netops-db.sh` on management hosts or load from HashiCorp Vault.

---

## Scripts Overview

### MySQL Scripts

#### `mysql/health-check.sh`
Comprehensive health check that validates:
- TCP connectivity and authentication
- Replication lag (if replica)
- Connection pool usage vs. `max_connections`
- Slow query log activity
- InnoDB buffer pool hit ratio
- Table sizes for key SRMDB tables
- Outputs structured **JSON report** for Grafana/Alertmanager parsing
- **Exit 0** = healthy, **Exit 1** = critical failure

```bash
# Run health check
./mysql/health-check.sh

# Run and parse specific metric
./mysql/health-check.sh | jq '.replication.lag_seconds'

# Run against specific host
MYSQL_HOST=mysql-replica.internal ./mysql/health-check.sh
```

#### `mysql/backup.sh`
Production-grade backup script:
- Per-database `mysqldump` with `--single-transaction` (InnoDB non-blocking)
- GZIP compression (`-9` level)
- 7-day local rotation
- Optional S3 upload with SSE-S3 encryption
- Timestamped log file

```bash
# Full backup of all SRMDB databases
./mysql/backup.sh

# Backup specific database only
DB_NAME=srmdb ./mysql/backup.sh --single-db

# Backup and upload to S3
S3_UPLOAD=true ./mysql/backup.sh
```

#### `mysql/restore.sh`
Safe restore with confirmation prompts:
- Restore from local file or S3
- Creates pre-restore backup snapshot
- Requires double confirmation for production
- Validates dump integrity before restore

```bash
# Restore from local file
./mysql/restore.sh --file /backups/mysql/srmdb_20260620.sql.gz

# Restore latest from S3
./mysql/restore.sh --s3 --database srmdb --date 2026-06-19
```

---

### PostgreSQL Scripts

#### `postgresql/health-check.sh`
PostgreSQL health check:
- Connection count vs. `max_connections`
- Replication lag (`pg_stat_replication`)
- Table bloat detection (`pg_stat_user_tables`)
- Long-running queries (`pg_stat_activity > 5 min`)
- Lock waits and deadlock detection
- Autovacuum status
- JSON output

```bash
./postgresql/health-check.sh | jq '.bloat.top_bloated_tables'
```

#### `postgresql/backup.sh`
pg_dump and optional WAL-G continuous archiving:
- `pg_dump` with custom format (`-Fc`) for selective restore
- `pg_basebackup` option for PITR-capable base backups
- WAL-G integration for continuous WAL archiving to S3
- Retention: 7 daily + 4 weekly + 12 monthly

```bash
# Standard pg_dump backup
./postgresql/backup.sh

# Base backup (for PITR)
./postgresql/backup.sh --mode basebackup

# WAL-G full backup
./postgresql/backup.sh --mode walg
```

---

### Vertica Scripts

#### `vertica/health-check.sh`
Vertica cluster health via `vsql`:
- Node status (`SYSTEM_TABLES.NODES`)
- K-safety check
- Disk space per node
- Active session count
- DX NetOps-specific: Flow ingestion rate (rows/min in `dc_netflow_records`)
- Metrics latency (max lag between poll_time and current time)

```bash
./vertica/health-check.sh | jq '.cluster.k_safety_status'
```

#### `vertica/admintools-wrapper.sh`
Safe wrapper for `admintools` operations:
- Functions: `start_db`, `stop_db`, `restart_db`, `node_status`, `backup_db`
- Pre-flight checks before destructive operations
- Logging to `/var/log/netops/admintools.log`
- Requires manual confirmation for `stop_db` in production

```bash
# Check all node statuses
./vertica/admintools-wrapper.sh node_status

# Stop database (requires confirmation)
./vertica/admintools-wrapper.sh stop_db

# Create backup to catalog
./vertica/admintools-wrapper.sh backup_db
```

---

## Logging

All scripts log to:
- **Stdout**: JSON-formatted health reports
- **File**: `/var/log/netops/db-ops/YYYY-MM-DD/` directory
- **Format**: `[TIMESTAMP] [LEVEL] [SCRIPT] message`

```
[2026-06-20T13:00:01Z] [INFO] [mysql-backup] Starting backup of srmdb
[2026-06-20T13:00:45Z] [INFO] [mysql-backup] Compressed: srmdb_20260620_130001.sql.gz (2.3GB)
[2026-06-20T13:01:12Z] [INFO] [mysql-backup] S3 upload: s3://dx-netops-backups/mysql/srmdb/...
[2026-06-20T13:01:15Z] [INFO] [mysql-backup] Cleaned up 3 backups older than 7 days
```

---

## Scheduling (Cron)

Add to `/etc/cron.d/netops-db-ops`:

```cron
# MySQL health check every 5 minutes
*/5 * * * * netops /opt/dbdops/scripts/mysql/health-check.sh >> /var/log/netops/mysql-health.log 2>&1

# MySQL backup nightly at 02:00
0 2 * * * netops /opt/dbdops/scripts/mysql/backup.sh >> /var/log/netops/mysql-backup.log 2>&1

# PostgreSQL backup nightly at 03:00
0 3 * * * netops /opt/dbdops/scripts/postgresql/backup.sh >> /var/log/netops/pg-backup.log 2>&1

# Vertica health check every 10 minutes
*/10 * * * * netops /opt/dbdops/scripts/vertica/health-check.sh >> /var/log/netops/vertica-health.log 2>&1
```

---

## Exit Codes

| Code | Meaning |
|------|---------|
| `0` | Success / Healthy |
| `1` | Critical failure (alert immediately) |
| `2` | Warning (monitor, non-critical) |
| `3` | Configuration error |
| `4` | Dependency missing (jq, aws, vsql not found) |

---

## Alerting Integration

Health check scripts are designed to integrate with:
- **Prometheus Pushgateway**: Push JSON metrics as Prometheus format
- **Nagios/NRPE**: Exit code 0/1/2 is nagios-compatible
- **PagerDuty**: Critical exit codes trigger PagerDuty via Alertmanager
- **Splunk**: Pipe JSON output to Splunk HEC endpoint

```bash
# Example: Push health check to Prometheus Pushgateway
./mysql/health-check.sh | jq -r '.metrics | to_entries[] | "\(.key) \(.value)"' | \
  curl --data-binary @- http://pushgateway:9091/metrics/job/mysql_health
```
