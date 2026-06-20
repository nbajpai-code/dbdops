# Liquibase Guide — DX NetOps Database Migrations

## Overview

Liquibase is the **primary schema migration tool** for this repository. It provides:
- **Declarative changelogs** (XML, YAML, JSON, SQL formats)
- **Ordered, tracked execution** via the `DATABASECHANGELOG` table
- **Built-in rollback** support (manual and auto-generated)
- **Contexts and labels** for environment-specific changes
- **Multi-database support** — MySQL, PostgreSQL, Vertica all supported

---

## Quick Reference

```bash
# Validate all changelogs (syntax check, no DB required)
liquibase --defaults-file=liquibase-mysql.properties validate

# Show pending changes
liquibase --defaults-file=liquibase-mysql.properties status --verbose

# Apply all pending changes
liquibase --defaults-file=liquibase-mysql.properties update

# Apply changes for a specific context (e.g., only dev)
liquibase --defaults-file=liquibase-mysql.properties update --contexts=dev

# Apply changes up to a specific tag
liquibase --defaults-file=liquibase-mysql.properties updateToTag v1.2.0

# Rollback last N changesets
liquibase --defaults-file=liquibase-mysql.properties rollbackCount 3

# Rollback to a tag
liquibase --defaults-file=liquibase-mysql.properties rollback v1.1.0

# Generate SQL (dry run — no execution)
liquibase --defaults-file=liquibase-mysql.properties updateSQL > pending.sql

# Tag current database state
liquibase --defaults-file=liquibase-mysql.properties tag v1.2.0

# Show full changelog history
liquibase --defaults-file=liquibase-mysql.properties history

# Diff two databases
liquibase --defaults-file=liquibase-mysql.properties diff \
  --referenceUrl="jdbc:mysql://staging-host:3306/srmdb" \
  --referenceUsername=admin \
  --referencePassword=secret

# Generate changelog from existing DB
liquibase --defaults-file=liquibase-mysql.properties generateChangeLog \
  --changeLogFile=generated-changelog.xml
```

---

## Changelog Structure

### Master Changelog

The master changelog (`changelog/db.changelog-master.xml`) is the entry point. It includes sub-changelogs using `<include>` or `<includeAll>`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<databaseChangeLog xmlns="http://www.liquibase.org/xml/ns/dbchangelog"
                   xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
                   xsi:schemaLocation="http://www.liquibase.org/xml/ns/dbchangelog
                   http://www.liquibase.org/xml/ns/dbchangelog/dbchangelog-4.27.xsd">

    <!-- Include all MySQL changesets -->
    <includeAll path="mysql/" relativeToChangelogFile="true"/>

</databaseChangeLog>
```

### Changeset ID Convention

```
{YYYY-MM-DD}-{NNN}-{description}
```

Example: `2024-01-15-001-create-device-table`

### Liquibase-Formatted SQL Example

```sql
-- liquibase formatted sql

-- changeset nbajpai:2024-01-15-001-create-device-table labels:v1.0 context:!test
CREATE TABLE device (
    id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    hostname    VARCHAR(255)    NOT NULL,
    ip_address  VARCHAR(45)     NOT NULL,
    PRIMARY KEY (id)
);

-- rollback DROP TABLE device;
```

---

## Contexts and Labels

### Contexts

Use **contexts** for environment-specific changes:

```bash
# Run only "dev" context changesets
liquibase update --contexts=dev

# Run dev AND shared (no context)
liquibase update --contexts="dev or !prod"
```

Common contexts in this repo:
- `dev` — Development-only data seeds or test schema
- `staging` — Staging-specific configs
- `prod` — Production-only DDL (e.g., partitioning)

### Labels

Use **labels** for version tracking:

```bash
# Run only v1.0 and v1.1 changesets
liquibase update --labels="v1.0 or v1.1"
```

---

## Rollback Best Practices

### Always Include Rollback Statements

```sql
-- changeset nbajpai:2024-01-15-002-add-alarm-severity
ALTER TABLE alarm ADD COLUMN severity TINYINT NOT NULL DEFAULT 3;

-- rollback ALTER TABLE alarm DROP COLUMN severity;
```

### Tag Before Major Deployments

```bash
# Tag production before deploying
liquibase tag pre-v2.0-deployment

# If deployment fails, rollback to tag
liquibase rollback pre-v2.0-deployment
```

---

## DX NetOps Specific Notes

### SRMDB (MySQL)
- Schema: `srmdb`
- Contains: `device`, `interface`, `alarm`, `alarm_history`, `report_schedule`
- High-frequency writes to `alarm` table — ensure indexes exist before heavy load

### Event Manager (MySQL)
- Schema: `event_manager`
- Contains: `event`, `event_policy`, `event_action`, `event_correlation`
- Event correlation rules are config-driven; schema changes are rare but high-risk

### Portal (PostgreSQL)
- Schema: `portal`
- Contains: `users`, `roles`, `permissions`, `sso_config`, `oauth_clients`
- OAuth 2.0 tables added in v12.x of DX NetOps

### Flow Analytics (Vertica)
- Schema: `netops_flow`
- Vertica `KSAFE 1` required for production (3-node minimum)
- Use `SEGMENTED BY` on `src_ip` or `timestamp` for flow tables

---

## CI/CD Integration

See `.github/workflows/liquibase-ci.yml` for the full pipeline. Key stages:

1. **Validate** — `liquibase validate` on all changelogs (no DB required)
2. **Test MySQL** — Spin up Docker MySQL, run `liquibase update`
3. **Test PostgreSQL** — Spin up Docker PostgreSQL, run `liquibase update`
4. **Deploy Staging** — Manual approval → `liquibase update --contexts=staging`
5. **Deploy Prod** — Manual approval + tag → `liquibase update --contexts=prod`

---

## Troubleshooting

| Problem | Solution |
|---|---|
| `Checksum mismatch` | Do NOT modify applied changesets. If truly needed: `liquibase clearCheckSums` + re-validate |
| `Lock table` stuck | `liquibase releaseLocks` — use with caution in multi-node setups |
| `ORA-00001 / Duplicate` | Changeset already applied — check `DATABASECHANGELOG` table |
| Vertica context failed | Vertica JDBC driver must be on classpath; download from Vertica documentation |
| `Out of order` | Enable `runOnChange` or set `--allow-unordered-migrations` |
