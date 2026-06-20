-- liquibase formatted sql
-- ============================================================
-- DX NetOps Device Manager Performance Indexes — MySQL 8.0
-- ============================================================
-- This changelog adds performance indexes to the SRMDB tables
-- created in 001-create-srmdb-tables.sql and
-- 002-create-event-manager-schema.sql.
--
-- Index strategy for DX NetOps query patterns:
--
--   1. Portal device list views (filter by condition, type, site)
--   2. Alarm console queries (active alarms by severity + device)
--   3. Event Manager correlation lookups (source_ip + OID + time)
--   4. Report Manager time-series queries (alarm_history by range)
--   5. NetOps API pagination queries (created_at, device_id combos)
--
-- IMPORTANT: Run with context=perf or context=prod only.
-- Adding indexes to large tables in production should be done
-- during maintenance windows using:
--   ALTER TABLE ... ADD INDEX ALGORITHM=INPLACE, LOCK=NONE;
-- All indexes below use the InnoDB online DDL mechanism.
-- ============================================================

-- ------------------------------------------------------------
-- Changeset 001: Composite index for Portal device list view
-- Query pattern:
--   SELECT * FROM device
--   WHERE is_managed = 1 AND condition > 0 AND site_code = ?
--   ORDER BY hostname LIMIT 50;
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-001 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add composite index for Portal device list view (managed + condition + site)
ALTER TABLE `device`
    ADD INDEX `idx_device_managed_condition_site` (`is_managed`, `condition`, `site_code`);
--rollback ALTER TABLE `device` DROP INDEX `idx_device_managed_condition_site`;

-- ------------------------------------------------------------
-- Changeset 002: Composite index for device search by type and condition
-- Query pattern (used in Fault Management dashboard):
--   SELECT * FROM device
--   WHERE device_type = 'ROUTER' AND condition >= 2
--   ORDER BY last_polled_at DESC;
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-002 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add composite index for device type + condition filter (Fault Management dashboard)
ALTER TABLE `device`
    ADD INDEX `idx_device_type_condition_polled` (`device_type`, `condition`, `last_polled_at`);
--rollback ALTER TABLE `device` DROP INDEX `idx_device_type_condition_polled`;

-- ------------------------------------------------------------
-- Changeset 003: Composite index for vendor + OS version reports
-- Query pattern (used in Inventory Reports):
--   SELECT vendor, os_version, COUNT(*) as count
--   FROM device WHERE is_managed = 1
--   GROUP BY vendor, os_version;
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-003 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add index for inventory reporting: vendor + OS version groupings
ALTER TABLE `device`
    ADD INDEX `idx_device_vendor_os_managed` (`vendor`, `os_version`, `is_managed`);
--rollback ALTER TABLE `device` DROP INDEX `idx_device_vendor_os_managed`;

-- ------------------------------------------------------------
-- Changeset 004: Composite index for active alarm console
-- Query pattern (Alarm Console — most critical unacked alarms):
--   SELECT a.*, d.hostname, d.site_code
--   FROM alarm a JOIN device d ON a.device_id = d.device_id
--   WHERE a.acknowledged = 0 AND a.severity >= 2
--   ORDER BY a.severity DESC, a.last_occurrence DESC
--   LIMIT 100;
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-004 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add composite index for Alarm Console (unacked + severity + occurrence time)
ALTER TABLE `alarm`
    ADD INDEX `idx_alarm_acked_severity_last_occ` (`acknowledged`, `severity`, `last_occurrence`);
--rollback ALTER TABLE `alarm` DROP INDEX `idx_alarm_acked_severity_last_occ`;

-- ------------------------------------------------------------
-- Changeset 005: Composite index for alarm class + severity lookup
-- Query pattern (NOC summary dashboard by alarm class):
--   SELECT alarm_class, severity, COUNT(*) as total
--   FROM alarm WHERE acknowledged = 0
--   GROUP BY alarm_class, severity;
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-005 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add composite index for NOC alarm class + severity summary
ALTER TABLE `alarm`
    ADD INDEX `idx_alarm_class_sev_acked` (`alarm_class`, `severity`, `acknowledged`);
--rollback ALTER TABLE `alarm` DROP INDEX `idx_alarm_class_sev_acked`;

-- ------------------------------------------------------------
-- Changeset 006: Index for alarm_history report range queries
-- Query pattern (Availability Report — hourly alarm count):
--   SELECT DATE_FORMAT(cleared_at,'%Y-%m-%d %H:00') as hour,
--          severity, COUNT(*) as alarms
--   FROM alarm_history
--   WHERE device_id = ? AND cleared_at BETWEEN ? AND ?
--   GROUP BY 1, 2;
-- Partition pruning handles the month-level slicing;
-- this index handles the device+time range within a partition.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-006 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add composite index for alarm_history device + time range reports
ALTER TABLE `alarm_history`
    ADD INDEX `idx_ah_device_cleared_sev` (`device_id`, `cleared_at`, `severity`);
--rollback ALTER TABLE `alarm_history` DROP INDEX `idx_ah_device_cleared_sev`;

-- ------------------------------------------------------------
-- Changeset 007: MTTR reporting index on alarm_history
-- Query pattern (MTTR Report):
--   SELECT device_id,
--          AVG(duration_seconds) as mttr_avg,
--          MAX(duration_seconds) as mttr_max
--   FROM alarm_history
--   WHERE alarm_class = 'NETWORK'
--     AND cleared_at BETWEEN ? AND ?
--     AND duration_seconds IS NOT NULL
--   GROUP BY device_id;
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-007 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add index for MTTR reporting: alarm_class + cleared window + duration
ALTER TABLE `alarm_history`
    ADD INDEX `idx_ah_class_cleared_duration` (`alarm_class`, `cleared_at`, `duration_seconds`);
--rollback ALTER TABLE `alarm_history` DROP INDEX `idx_ah_class_cleared_duration`;

-- ------------------------------------------------------------
-- Changeset 008: Event Manager correlation lookup index
-- Query pattern (EM correlation engine — find open correlations):
--   SELECT * FROM event_correlation
--   WHERE correlation_key = ?
--     AND status = 'OPEN'
--     AND last_event_at > DATE_SUB(NOW(), INTERVAL 5 MINUTE);
-- This is called on every incoming event — must be very fast.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-008 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add high-performance index for EM correlation engine lookups
ALTER TABLE `event_correlation`
    ADD INDEX `idx_ec_key_status_last_event` (`correlation_key`(191), `status`, `last_event_at`);
--rollback ALTER TABLE `event_correlation` DROP INDEX `idx_ec_key_status_last_event`;

-- ------------------------------------------------------------
-- Changeset 009: Event table time-based lookup index
-- Query pattern (Event Viewer — recent events from an IP):
--   SELECT * FROM event
--   WHERE source_ip = ?
--     AND received_at > DATE_SUB(NOW(), INTERVAL 1 HOUR)
--   ORDER BY received_at DESC
--   LIMIT 200;
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-009 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add index for Event Viewer source IP + time range queries
ALTER TABLE `event`
    ADD INDEX `idx_event_src_ip_recv_time` (`source_ip`, `received_at`);
--rollback ALTER TABLE `event` DROP INDEX `idx_event_src_ip_recv_time`;

-- ------------------------------------------------------------
-- Changeset 010: Full-text index on event message (optional)
-- Applied only in dev/staging for search-based debugging.
-- Full-text search on large event tables in production is
-- offloaded to Elasticsearch or Splunk.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-010 dbms:mysql context:dev,staging labels:release-24.2
--comment Add full-text index on event message fields for dev/staging search
ALTER TABLE `event`
    ADD FULLTEXT INDEX `ft_event_title_message` (`event_title`, `event_message`);
--rollback ALTER TABLE `event` DROP INDEX `ft_event_title_message`;

-- ------------------------------------------------------------
-- Changeset 011: Interface flow-enabled lookup index
-- Query pattern (NetOps Flow — find all flow-enabled interfaces):
--   SELECT i.*, d.hostname, d.ip_address
--   FROM interface i JOIN device d ON i.device_id = d.device_id
--   WHERE i.flow_enabled = 1
--     AND d.is_managed = 1
--   ORDER BY d.hostname, i.if_name;
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-011 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add index for NetOps Flow: flow-enabled interfaces lookup
ALTER TABLE `interface`
    ADD INDEX `idx_iface_flow_enabled_device` (`flow_enabled`, `device_id`, `if_oper_status`);
--rollback ALTER TABLE `interface` DROP INDEX `idx_iface_flow_enabled_device`;

-- ------------------------------------------------------------
-- Changeset 012: Report schedule execution index
-- Query pattern (Report Manager job picker):
--   SELECT * FROM report_schedule
--   WHERE is_enabled = 1
--     AND (last_run_at IS NULL OR last_run_at < DATE_SUB(NOW(), INTERVAL 1 HOUR))
--   ORDER BY priority;
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-01-012 dbms:mysql context:dev,staging,prod,perf labels:release-24.2
--comment Add index for Report Manager schedule picker (enabled + last_run_at)
ALTER TABLE `report_schedule`
    ADD INDEX `idx_rpt_enabled_last_run` (`is_enabled`, `last_run_at`);
--rollback ALTER TABLE `report_schedule` DROP INDEX `idx_rpt_enabled_last_run`;
