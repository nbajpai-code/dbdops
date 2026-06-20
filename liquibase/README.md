# Liquibase Database Change Management — Broadcom DX NetOps

## Overview

This directory contains all Liquibase-managed database migrations for the
**Broadcom DX NetOps** platform. Liquibase tracks, versions, and deploys
schema changes across three relational data stores:

| Database | Role in DX NetOps | Schema(s) |
|---|---|---|
| **MySQL 8.0** | Portal config, SRMDB reporting, Event Manager | `srmdb`, `event_mgr`, `portal_config` |
| **PostgreSQL 15** | Cloud-native Portal services, SSO, API gateway | `portal`, `iam`, `oauth` |
| **Vertica 23.x** | NetOps Flow analytics, performance metrics (MPP) | `netops_flow`, `perf_metrics` |

> **Why Liquibase?**  
> DX NetOps deployments span on-prem, containerized, and SaaS-hosted environments.
> Liquibase provides a single source of truth for schema state, enabling
> repeatable deployments across dev → staging → production with full rollback
> capability.

---

## Directory Structure

```
liquibase/
├── README.md                          ← This file
├── liquibase.properties.template      ← Generic properties template
├── liquibase-mysql.properties         ← MySQL / SRMDB connection
├── liquibase-postgres.properties      ← PostgreSQL / Portal connection
├── docker-compose.yml                 ← Local dev environment
└── changelog/
    ├── db.changelog-master.xml        ← Root changelog (includes all others)
    ├── mysql/
    │   ├── 001-create-srmdb-tables.sql
    │   ├── 002-create-event-manager-schema.sql
    │   └── 003-add-device-manager-indexes.sql
    ├── postgresql/
    │   ├── 001-create-portal-schema.sql
    │   └── 002-create-user-management.sql
    └── vertica/
        ├── 001-create-flow-analytics-tables.sql
        └── 002-create-performance-metrics-schema.sql
```

---

## Prerequisites

| Tool | Version | Notes |
|---|---|---|
| Liquibase CLI | ≥ 4.25 | [Download](https://www.liquibase.org/download) |
| Java | 11 or 17 | LTS required |
| MySQL Connector/J | 8.0.x | Place in `lib/` |
| PostgreSQL JDBC | 42.6.x | Place in `lib/` |
| Vertica JDBC | 23.x | Place in `lib/` |

### Install via SDKMAN (recommended for local dev)

```bash
sdk install java 17.0.9-tem
# Download Liquibase and extract to /opt/liquibase
export PATH=$PATH:/opt/liquibase
liquibase --version
```

---

## Quick Start

### 1. Copy and configure properties

```bash
# MySQL / SRMDB
cp liquibase.properties.template liquibase-mysql.properties
# Edit with your environment values — see liquibase-mysql.properties for DX NetOps defaults

# PostgreSQL / Portal
cp liquibase.properties.template liquibase-postgres.properties
```

### 2. Validate changelog (dry run)

```bash
# Validate without executing
liquibase --defaults-file=liquibase-mysql.properties validate

# Preview SQL that would be executed
liquibase --defaults-file=liquibase-mysql.properties updateSQL
```

### 3. Apply pending migrations

```bash
# Apply all pending changesets (MySQL / SRMDB)
liquibase --defaults-file=liquibase-mysql.properties update

# Apply to a specific context (e.g., dev environment)
liquibase --defaults-file=liquibase-mysql.properties \
  --contexts=dev update

# Apply with a label filter (fine-grained rollout)
liquibase --defaults-file=liquibase-mysql.properties \
  --labels="release-24.2" update
```

### 4. Check migration status

```bash
liquibase --defaults-file=liquibase-mysql.properties status --verbose
liquibase --defaults-file=liquibase-mysql.properties history
```

### 5. Rollback

```bash
# Roll back last N changesets
liquibase --defaults-file=liquibase-mysql.properties rollbackCount 3

# Roll back to a specific tag
liquibase --defaults-file=liquibase-mysql.properties rollback v24.1.0

# Roll back to a date
liquibase --defaults-file=liquibase-mysql.properties \
  rollbackToDate 2024-01-15T00:00:00
```

### 6. Tag a release

```bash
liquibase --defaults-file=liquibase-mysql.properties tag v24.2.0
```

---

## Contexts in DX NetOps

Contexts allow changesets to be conditionally applied based on the deployment
environment. DX NetOps uses the following context convention:

| Context | Usage |
|---|---|
| `dev` | Local developer machines, Docker Compose stacks |
| `staging` | QA / integration environment; mirrors production schema |
| `prod` | Production deployments — only stable, reviewed changesets |
| `seed` | Reference/seed data inserts (not run in bare-schema deployments) |
| `perf` | Performance-tuning indexes and partitions applied only to perf/prod |

### Specifying a context at runtime

```bash
liquibase --defaults-file=liquibase-mysql.properties \
  --contexts="prod,seed" update
```

### In the changelog (XML)

```xml
<changeSet id="seed-default-roles" author="platform-team" context="seed,dev">
    <insert tableName="roles">
        <column name="role_name" value="NETOPS_ADMIN"/>
    </insert>
</changeSet>
```

---

## Labels vs Contexts

| Feature | Contexts | Labels |
|---|---|---|
| **Purpose** | Environment targeting | Feature/release grouping |
| **Logic** | OR across comma-separated values | Supports AND, OR, NOT expressions |
| **Typical use** | `dev`, `staging`, `prod` | `release-24.2`, `hotfix-KT-8821` |

### Label expression examples

```bash
# Only apply changesets for release 24.2
liquibase update --labels="release-24.2"

# Apply 24.2 OR hotfix
liquibase update --labels="release-24.2 OR hotfix-KT-8821"

# Apply 24.2 AND NOT experimental
liquibase update --labels="release-24.2 AND NOT experimental"
```

---

## Rollback Strategy

### Always provide rollback blocks

Every changeset that modifies schema should include a rollback:

```sql
--changeset platform:20240301-001 dbms:mysql
CREATE TABLE device (
    device_id    BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    hostname     VARCHAR(255)    NOT NULL
);
--rollback DROP TABLE IF EXISTS device;
```

### Rollback limitations

- DDL changes in MySQL are **not transactional** (no implicit rollback on failure).
  Use `runInTransaction: false` if combining DDL+DML.
- Vertica does **not** support transactional DDL. Always test rollback scripts
  manually before tagging a production release.

---

## Best Practices for DX NetOps

### Naming Convention

```
<NNN>-<short-description>.sql
001-create-srmdb-tables.sql
002-create-event-manager-schema.sql
003-add-device-manager-indexes.sql
```

### Changeset ID Convention

```
<YYYY-MM-DD>-<sequential-number>
--changeset platform-team:2024-03-01-001
```

### One Logical Change Per Changeset

Split large changes into atomic units. For example, adding a column and
backfilling it are two separate changesets — the backfill can be skipped
in staging if the table is large.

### Never Edit a Deployed Changeset

Once a changeset has been applied to **any** environment:
- Do **not** modify the changeset.
- Create a new changeset for corrections.
- Liquibase detects checksum mismatches and will **fail** the run.

### Use `runOnChange: true` Sparingly

Reserved for views, stored procedures, and functions that are safe to re-apply:

```sql
--changeset platform-team:view-active-alarms runOnChange:true
CREATE OR REPLACE VIEW vw_active_alarms AS ...
--rollback DROP VIEW IF EXISTS vw_active_alarms;
```

### Separate DDL from DML

Keep schema changes (DDL) and data changes (DML) in separate changesets.
This allows data migrations to be skipped in environments without production
data.

### Always Test Rollbacks in Staging

```bash
# Apply
liquibase --defaults-file=liquibase-mysql.properties \
  --contexts=staging update

# Verify
mysql -u srmdb_app -p srmdb -e "SHOW TABLES;"

# Rollback and verify
liquibase --defaults-file=liquibase-mysql.properties rollbackCount 1
mysql -u srmdb_app -p srmdb -e "SHOW TABLES;"
```

---

## DATABASECHANGELOG Table

Liquibase tracks applied changesets in the `DATABASECHANGELOG` table. Key columns:

| Column | Description |
|---|---|
| `ID` | Changeset ID from `--changeset author:id` |
| `AUTHOR` | Author from changeset header |
| `FILENAME` | Path to the changelog file |
| `DATEEXECUTED` | Timestamp of application |
| `ORDEREXECUTED` | Sequential order |
| `MD5SUM` | Checksum — breaks if changeset is edited |
| `DESCRIPTION` | Auto-generated description |
| `CONTEXTS` | Contexts in which this changeset ran |
| `LABELS` | Labels assigned to this changeset |
| `DEPLOYMENT_ID` | Unique ID per `liquibase update` run |

### Useful queries

```sql
-- View last 10 applied changesets
SELECT id, author, filename, dateexecuted, description
FROM DATABASECHANGELOG
ORDER BY orderexecuted DESC
LIMIT 10;

-- Find changesets from a specific deployment
SELECT * FROM DATABASECHANGELOG
WHERE deployment_id = '9876543210';
```

---

## CI/CD Integration (GitHub Actions example)

```yaml
name: DB Migrations — DX NetOps SRMDB

on:
  push:
    branches: [main]
    paths:
      - 'liquibase/changelog/mysql/**'

jobs:
  migrate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Run Liquibase Update
        uses: liquibase/liquibase-github-action@v7
        with:
          operation: update
          classpath: liquibase/lib
          changeLogFile: liquibase/changelog/db.changelog-master.xml
          username: ${{ secrets.SRMDB_USER }}
          password: ${{ secrets.SRMDB_PASSWORD }}
          url: ${{ secrets.SRMDB_JDBC_URL }}
          extraArgs: "--contexts=prod --labels=release-${{ github.run_number }}"
```

---

## Troubleshooting

### Checksum mismatch error

```
Validation failed for changeset ...
Caused by: liquibase.exception.ValidationFailedException:
  1 change sets check sum ... was: ... but is now: ...
```

**Cause**: A deployed changeset was modified.  
**Fix** (non-prod only): `liquibase clearCheckSums` then rerun `liquibase validate`.  
**Fix** (prod): Never modify deployed changesets. Create a corrective changeset.

### Lock stuck (DATABASECHANGELOGLOCK)

```bash
liquibase --defaults-file=liquibase-mysql.properties releaseLocks
```

### Driver not found

Ensure the JDBC driver JAR is in the `lib/` directory or specified via
`--classpath`. For MySQL:

```bash
cp mysql-connector-j-8.0.33.jar liquibase/lib/
```

---

## References

- [Liquibase Docs](https://docs.liquibase.com)
- [Liquibase SQL Format](https://docs.liquibase.com/concepts/changelogs/sql-format.html)
- [Broadcom DX NetOps Database Guide](https://techdocs.broadcom.com/dx-netops)
- [MySQL 8.0 JDBC Driver](https://dev.mysql.com/downloads/connector/j/)
- [Vertica JDBC Driver](https://www.vertica.com/download/vertica/client-drivers/)
