-- =============================================================================
-- R__Create_Reporting_Views.sql
-- DX NetOps SRMDB — Repeatable Migration: Reporting Views
-- These views are re-created whenever this file changes (checksum-based).
-- Used by the Report Manager service and NOC dashboards.
-- =============================================================================

-- Drop existing views before re-creating (idempotent)
DROP VIEW IF EXISTS v_active_alarms;
DROP VIEW IF EXISTS v_device_health_summary;
DROP VIEW IF EXISTS v_alarm_mttr;
DROP VIEW IF EXISTS v_top_alarm_devices;

-- ── v_active_alarms ───────────────────────────────────────────────────────────
-- NOC dashboard view: all unacknowledged active alarms with device context.
-- Queried every 30 seconds by the portal dashboard service.
CREATE VIEW v_active_alarms AS
SELECT
    a.id                                          AS alarm_id,
    a.alarm_type,
    CASE a.severity
        WHEN 1 THEN 'Critical'
        WHEN 2 THEN 'Major'
        WHEN 3 THEN 'Minor'
        WHEN 4 THEN 'Warning'
        WHEN 5 THEN 'Info'
        ELSE 'Unknown'
    END                                           AS severity_label,
    a.severity                                    AS severity_num,
    a.message,
    a.occurrence_count,
    a.first_occurrence,
    a.last_occurrence,
    TIMESTAMPDIFF(SECOND, a.first_occurrence, NOW()) AS age_seconds,
    d.hostname,
    d.ip_address,
    d.device_type,
    d.vendor,
    i.if_name                                     AS interface_name,
    i.if_alias                                    AS interface_alias
FROM alarm a
JOIN device    d ON d.id = a.device_id
LEFT JOIN interface i ON i.id = a.interface_id
WHERE a.acknowledged = 0
ORDER BY a.severity ASC, a.first_occurrence DESC;

-- ── v_device_health_summary ───────────────────────────────────────────────────
-- Per-device health rollup: total alarms by severity, last alarm time.
-- Used in executive summary reports.
CREATE VIEW v_device_health_summary AS
SELECT
    d.id                                                          AS device_id,
    d.hostname,
    d.ip_address,
    d.device_type,
    d.vendor,
    d.status                                                      AS polling_status,
    d.last_seen,
    COUNT(a.id)                                                   AS active_alarm_count,
    SUM(CASE WHEN a.severity = 1 THEN 1 ELSE 0 END)              AS critical_count,
    SUM(CASE WHEN a.severity = 2 THEN 1 ELSE 0 END)              AS major_count,
    SUM(CASE WHEN a.severity = 3 THEN 1 ELSE 0 END)              AS minor_count,
    SUM(CASE WHEN a.severity <= 2 AND a.acknowledged = 0 THEN 1 ELSE 0 END) AS unacked_critical_major,
    MIN(CASE WHEN a.acknowledged = 0 THEN a.severity END)         AS worst_active_severity,
    MAX(a.last_occurrence)                                        AS last_alarm_time
FROM device d
LEFT JOIN alarm a ON a.device_id = d.id AND a.acknowledged = 0
GROUP BY d.id, d.hostname, d.ip_address, d.device_type, d.vendor, d.status, d.last_seen;

-- ── v_alarm_mttr ─────────────────────────────────────────────────────────────
-- Mean Time To Repair (MTTR) by alarm type, based on alarm_history.
-- Used in SLA and operational performance reports.
CREATE VIEW v_alarm_mttr AS
SELECT
    alarm_type,
    COUNT(*)                                        AS total_occurrences,
    AVG(duration_seconds)                           AS avg_duration_seconds,
    AVG(duration_seconds) / 60.0                    AS avg_duration_minutes,
    MIN(duration_seconds)                           AS min_duration_seconds,
    MAX(duration_seconds)                           AS max_duration_seconds,
    PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY duration_seconds)
                                                    AS p95_duration_seconds,
    COUNT(DISTINCT device_id)                       AS affected_device_count,
    MIN(cleared_at)                                 AS first_seen,
    MAX(cleared_at)                                 AS last_seen
FROM alarm_history
WHERE duration_seconds IS NOT NULL
GROUP BY alarm_type;

-- ── v_top_alarm_devices ───────────────────────────────────────────────────────
-- Top 50 most problematic devices by alarm count (last 30 days).
-- Used in capacity planning and NOC escalation reports.
CREATE VIEW v_top_alarm_devices AS
SELECT
    d.hostname,
    d.ip_address,
    d.device_type,
    d.vendor,
    COUNT(ah.id)                                     AS alarm_count_30d,
    SUM(CASE WHEN ah.severity = 1 THEN 1 ELSE 0 END) AS critical_30d,
    SUM(CASE WHEN ah.severity = 2 THEN 1 ELSE 0 END) AS major_30d,
    AVG(ah.duration_seconds) / 60.0                  AS avg_mttr_minutes,
    MAX(ah.cleared_at)                               AS last_alarm_cleared
FROM alarm_history ah
JOIN device d ON d.id = ah.device_id
WHERE ah.cleared_at >= DATE_SUB(NOW(), INTERVAL 30 DAY)
GROUP BY d.id, d.hostname, d.ip_address, d.device_type, d.vendor
ORDER BY alarm_count_30d DESC
LIMIT 50;
