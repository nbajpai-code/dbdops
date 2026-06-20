# Zero-Downtime Migration — Expand/Contract Pattern

## Overview

The **Expand/Contract** (also called Blue/Green Schema) pattern enables schema changes without taking the application offline. This is essential for DX NetOps SRMDB changes where 24/7 availability is required.

### When to Use This Pattern
- Renaming a column
- Changing a column's data type
- Splitting one column into two
- Moving a table to a different schema

### The 3 Phases

```
Phase 1: EXPAND  → Add new column alongside old (both exist)
Phase 2: MIGRATE → Application writes to both; backfill data from old to new
Phase 3: CONTRACT→ Remove old column (after all application code updated)
```

---

## Example: Renaming `device_type` to `device_category` in SRMDB

### Business Context
The `device` table has a column `device_type` (VARCHAR 100) that needs to be renamed to `device_category` to align with new DX NetOps taxonomy. The table has 500K+ rows and the portal is running 24/7.

---

## Phase 1: Expand

**File:** `01-expand.sql`

Apply this changeset first. The application continues reading from `device_type` (unchanged):

```sql
-- liquibase formatted sql
-- changeset nbajpai:2024-02-01-001-expand-device-category labels:v2.1 context:!test
-- comment: PHASE 1 of zero-downtime migration: add new device_category column alongside device_type
--          Application still reads/writes device_type. Both columns will exist simultaneously.

ALTER TABLE device
    ADD COLUMN device_category VARCHAR(100) NULL
    COMMENT 'Replaces device_type column. Populated during migration phase.';

-- Add index on new column (online DDL - no lock in MySQL 8.0)
ALTER TABLE device
    ADD INDEX idx_device_category (device_category)
    ALGORITHM=INPLACE, LOCK=NONE;

-- rollback ALTER TABLE device DROP INDEX idx_device_category, DROP COLUMN device_category;
```

---

## Phase 2: Migrate Data

**File:** `02-migrate-data.sql`

Backfill `device_category` from `device_type` in batches (to avoid locking the table for long):

```sql
-- Run this as a script, NOT a Liquibase changeset (it's a one-time data migration)
-- This script migrates data in batches of 10,000 rows to minimize lock time

DELIMITER $$
CREATE PROCEDURE migrate_device_category()
BEGIN
    DECLARE done INT DEFAULT FALSE;
    DECLARE batch_size INT DEFAULT 10000;
    DECLARE affected_rows INT;

    REPEAT
        UPDATE device
        SET device_category = device_type
        WHERE device_category IS NULL
          AND device_type IS NOT NULL
        LIMIT batch_size;

        SET affected_rows = ROW_COUNT();

        -- Small sleep to reduce replication lag impact
        DO SLEEP(0.1);

    UNTIL affected_rows = 0 END REPEAT;

    -- Verify migration completeness
    SELECT 
        COUNT(*) AS total_devices,
        SUM(CASE WHEN device_category IS NULL THEN 1 ELSE 0 END) AS unmigrated
    FROM device;
END$$
DELIMITER ;

CALL migrate_device_category();
DROP PROCEDURE migrate_device_category;
```

### Application Change (during Phase 2)
Update the application to write to BOTH columns simultaneously:
```python
# Before (reads/writes device_type only)
device.device_type = "Router"

# During migration (writes to both)
device.device_type = "Router"      # Keep writing old column
device.device_category = "Router"  # Also write new column
```

---

## Phase 3: Contract

**File:** `03-contract.sql`

Only apply this **after** all application code has been updated to use `device_category` exclusively and deployed:

```sql
-- liquibase formatted sql
-- changeset nbajpai:2024-02-15-001-contract-drop-device-type labels:v2.2 context:!test
-- comment: PHASE 3 of zero-downtime migration: drop legacy device_type column.
--          PREREQUISITE: All application code must be updated to use device_category.
--          PREREQUISITE: All pods/instances must be running the new application version.
--          Verify with: SELECT COUNT(*) FROM device WHERE device_category IS NULL;
--          Should return 0 before running this changeset.

-- Safety check: ensure all rows migrated
-- (This will fail if any unmigrated rows exist)
SET @unmigrated = (SELECT COUNT(*) FROM device WHERE device_category IS NULL);
SELECT IF(@unmigrated > 0,
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Migration incomplete: device_category has NULL values',
    'Migration complete - safe to proceed');

ALTER TABLE device
    MODIFY COLUMN device_category VARCHAR(100) NOT NULL
    COMMENT 'Device taxonomy category (replaces device_type column, migrated 2024-02)';

ALTER TABLE device DROP COLUMN device_type;

-- rollback
-- rollback ALTER TABLE device ADD COLUMN device_type VARCHAR(100) NULL;
-- rollback UPDATE device SET device_type = device_category;
-- rollback ALTER TABLE device MODIFY COLUMN device_type VARCHAR(100) NOT NULL;
-- rollback ALTER TABLE device MODIFY COLUMN device_category VARCHAR(100) NULL;
```

---

## Timeline

```
Week 1:  Apply Phase 1 (Expand) → Deploy to all environments
Week 2:  Apply Phase 2 (Data migration script) → Application writes to both columns
Week 3:  Update ALL application code to use device_category → Deploy
Week 4:  Verify 0 unmigrated rows → Apply Phase 3 (Contract)
```

---

## Monitoring During Migration

```sql
-- Check migration progress (run during Phase 2)
SELECT
    COUNT(*) AS total,
    SUM(CASE WHEN device_category IS NOT NULL THEN 1 ELSE 0 END) AS migrated,
    SUM(CASE WHEN device_category IS NULL THEN 1 ELSE 0 END) AS remaining,
    ROUND(100.0 * SUM(CASE WHEN device_category IS NOT NULL THEN 1 ELSE 0 END) / COUNT(*), 2) AS pct_complete
FROM device;
```
