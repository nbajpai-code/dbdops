# Flyway Guide — SQL-First Database Migrations

## Overview

Flyway is the **SQL-first alternative** to Liquibase in this repository. Choose Flyway when:
- Your team prefers raw SQL over XML/YAML changelogs
- You want a simple, low-ceremony migration tool
- You're working in a Spring Boot / Java application with built-in Flyway support
- Rollback complexity is low (linear versioning)

Choose Liquibase when you need: complex rollbacks, multi-DB abstraction, contexts/labels, or diff-based changelogs.

---

## Naming Conventions

```
Versioned migrations:  V{version}__{description}.sql
                       V1__Create_SRMDB_Schema.sql
                       V1.2__Add_alarm_index.sql
                       V2__Add_NetOps_Event_Tables.sql

Repeatable migrations: R__{description}.sql
                       R__Create_Reporting_Views.sql
                       R__Refresh_Device_Summary.sql

Undo migrations:       U{version}__{description}.sql  (Flyway Teams)
                       U2__Undo_NetOps_Event_Tables.sql
```

**Rules:**
- Double underscore (`__`) separates version from description
- Underscores in description are converted to spaces in the UI
- Version numbers must be unique and ordered
- Never modify an applied versioned migration — Flyway will detect checksum changes

---

## Quick Reference

```bash
# Show migration status
flyway -configFiles=flyway.conf info

# Validate pending migrations (checksum check + syntax)
flyway -configFiles=flyway.conf validate

# Apply pending migrations
flyway -configFiles=flyway.conf migrate

# Baseline an existing database (for first-time Flyway adoption)
flyway -configFiles=flyway.conf baseline

# Repair checksum mismatches (use with caution)
flyway -configFiles=flyway.conf repair

# Clean database — DANGER: drops all objects (dev only!)
flyway -configFiles=flyway.conf clean

# Undo last versioned migration (Flyway Teams)
flyway -configFiles=flyway.conf undo
```

---

## Configuration

Copy `flyway.conf.template` to `flyway.conf` and fill in your values:

```properties
flyway.url=jdbc:mysql://localhost:3306/srmdb
flyway.user=srmdb_admin
flyway.password=<vault-managed>
flyway.schemas=srmdb
flyway.locations=filesystem:mysql
flyway.baselineOnMigrate=false
flyway.validateOnMigrate=true
flyway.outOfOrder=false
flyway.table=flyway_schema_history
```

---

## Versioned vs. Repeatable Migrations

### Versioned (`V`)
Applied **once**, in order, tracked by version number.

```sql
-- V2__Add_NetOps_Event_Tables.sql
CREATE TABLE event (
    id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    event_type  VARCHAR(100)    NOT NULL,
    severity    TINYINT         NOT NULL DEFAULT 3,
    device_id   BIGINT UNSIGNED,
    created_at  DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    INDEX idx_event_type (event_type),
    INDEX idx_severity (severity)
);
```

### Repeatable (`R`)
Re-applied **whenever the checksum changes**. Use for views, stored procedures, and functions:

```sql
-- R__Create_Reporting_Views.sql
-- This view is re-created whenever this file changes
CREATE OR REPLACE VIEW v_active_alarms AS
SELECT
    a.id,
    a.severity,
    d.hostname,
    a.created_at
FROM alarm a
JOIN device d ON d.id = a.device_id
WHERE a.acknowledged = 0
ORDER BY a.severity DESC;
```

---

## DX NetOps Migration Patterns

### Handling the SRMDB Baseline
If adopting Flyway in an environment where SRMDB already exists:

```bash
# 1. Create V1 as your "baseline" (matches current schema)
# 2. Baseline the existing database at version 1
flyway -configFiles=flyway-mysql.conf baseline -baselineVersion=1 -baselineDescription="Initial SRMDB Schema"

# 3. Now V1 is marked as applied; V2+ will run normally
flyway -configFiles=flyway-mysql.conf migrate
```

### Safe Column Addition
```sql
-- V3__Add_device_last_seen.sql
-- Safe to add NULLable column with default — no lock on large tables
ALTER TABLE device
    ADD COLUMN last_seen DATETIME(3) NULL DEFAULT NULL COMMENT 'Last polling timestamp from SpectroSERVER';

CREATE INDEX idx_device_last_seen ON device (last_seen);
```

### Large Table Index (Online DDL)
```sql
-- V4__Add_alarm_composite_index.sql
-- MySQL 8.0 Online DDL: ALGORITHM=INPLACE, LOCK=NONE for index creation
ALTER TABLE alarm
    ADD INDEX idx_alarm_device_severity (device_id, severity, created_at) 
    ALGORITHM=INPLACE, LOCK=NONE;
```

---

## CI/CD Integration

See `.github/workflows/flyway-ci.yml` for the full pipeline:

```yaml
# Pipeline stages:
# 1. flyway validate   — Checksum + syntax validation (no DB needed with dry-run)
# 2. flyway migrate    — Apply to ephemeral Docker DB in CI
# 3. flyway migrate    — Apply to staging (manual gate)
# 4. flyway migrate    — Apply to production (manual gate + change window)
```

---

## Flyway vs. Liquibase — When to Use Which

| Scenario | Recommendation |
|---|---|
| Simple SQL migrations, Spring Boot app | **Flyway** |
| Complex rollback requirements | **Liquibase** |
| Multi-database (MySQL + PostgreSQL + Vertica) with same changeset | **Liquibase** |
| Team prefers raw SQL, no XML/YAML | **Flyway** |
| Enterprise audit trail, policy enforcement | **Liquibase** |
| Rapid iteration on small team | **Flyway** |
| Environment-specific changes (dev-only seeds) | **Liquibase** (contexts) |

---

## Troubleshooting

| Problem | Solution |
|---|---|
| `Validate failed: Checksum mismatch` | NEVER modify applied migrations. Fix forward with a new version. |
| `Found more than one migration with version` | Check for duplicate version numbers in your SQL files |
| `Schema history table not found` | First run — use `flyway baseline` or ensure `baselineOnMigrate=true` |
| `outOfOrder migrations detected` | Enable `flyway.outOfOrder=true` in non-prod only |
| `flyway clean` wiped my database | ⚠️ This is expected — never run `clean` in production |
