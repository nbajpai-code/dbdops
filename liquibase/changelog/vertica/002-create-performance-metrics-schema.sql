-- liquibase formatted sql
-- ============================================================
-- DX NetOps Performance Metrics Schema — Vertica 23.x
-- ============================================================
-- This schema stores polled performance metrics from managed
-- network devices. DX NetOps polls devices via SNMP every
-- 5 minutes (configurable: 1–15 min) and stores metrics here.
--
-- Metric types:
--   CPU utilization   - device_metrics table
--   Memory usage      - device_metrics table
--   Interface in/out  - interface_metrics table
--   Custom MIB polled - custom_metrics table
--   Aggregated KPIs   - metric_aggregates table
--
-- Data volume: ~300 million rows/day at 1000 devices × 50 ifaces
--   Compressed with Vertica's LZO + column encoding
--   Expected compression ratio: 10:1 to 20:1
--
-- Vertica Projection Strategy:
--   1. Superprojection: all columns, ORDER BY device + time
--   2. Time-series projection: time-sorted for dashboard queries
--   3. Aggregation projection: pre-sorted for GROUP BY queries
-- ============================================================

-- ------------------------------------------------------------
-- Changeset 001: Create perf_metrics schema
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-15-001 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create perf_metrics schema for DX NetOps device and interface performance data
CREATE SCHEMA IF NOT EXISTS perf_metrics;
--rollback DROP SCHEMA IF EXISTS perf_metrics CASCADE;

-- ------------------------------------------------------------
-- Changeset 002: device_metrics table
-- Per-device performance metrics: CPU, memory, temperature,
-- custom SNMP scalars. One row per device per poll cycle.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-15-002 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create device_metrics table — per-device SNMP performance metrics (CPU, memory, etc.)
CREATE TABLE perf_metrics.device_metrics (
    -- Time dimension
    poll_time           TIMESTAMP   NOT NULL ENCODING DELTAVAL
                            COMMENT 'Poll timestamp (UTC) — truncate to 5min for time-bucket aggregation',
    poll_interval_sec   SMALLINT    NOT NULL DEFAULT 300 ENCODING RLE
                            COMMENT 'Poll interval in seconds (300 = 5 minutes)',

    -- Device identity (denormalized for query performance — avoid cross-DB joins)
    device_id           BIGINT      NOT NULL ENCODING RLE
                            COMMENT 'Matches srmdb.device.device_id',
    hostname            VARCHAR(255) NOT NULL ENCODING RLE,
    ip_address          VARCHAR(45) NOT NULL ENCODING RLE,
    device_type         VARCHAR(50)          ENCODING RLE,
    site_code           VARCHAR(50)          ENCODING RLE,

    -- CPU metrics (values 0–100)
    cpu_util_pct        FLOAT                ENCODING COMMONDELTA
                            COMMENT 'CPU utilization percentage (1-min avg from SNMP)',
    cpu_5min_util_pct   FLOAT                ENCODING COMMONDELTA
                            COMMENT '5-minute CPU average (cisco: cpmCPUTotal5minRev)',
    cpu_core_count      SMALLINT             ENCODING RLE
                            COMMENT 'Number of CPU cores / processing entities',

    -- Memory metrics (bytes)
    mem_total_bytes     BIGINT               ENCODING DELTAVAL
                            COMMENT 'Total physical memory (from SNMP ciscoMemoryPool or hrStorageSize)',
    mem_used_bytes      BIGINT               ENCODING DELTAVAL,
    mem_free_bytes      BIGINT               ENCODING DELTAVAL,
    mem_util_pct        FLOAT                ENCODING COMMONDELTA
                            COMMENT 'Derived: mem_used_bytes / mem_total_bytes × 100',

    -- Buffer pool / cache (Cisco / Juniper specific)
    buffer_pool_pct     FLOAT                ENCODING COMMONDELTA,
    io_wait_pct         FLOAT                ENCODING COMMONDELTA,

    -- Temperature (hardware health)
    cpu_temp_celsius    FLOAT                ENCODING COMMONDELTA,
    ambient_temp_celsius FLOAT               ENCODING COMMONDELTA,

    -- System uptime
    sys_uptime_hundredths BIGINT             ENCODING DELTAVAL
                            COMMENT 'sysUpTime in hundredths of a second (resets on device reboot)',

    -- SNMP poll metadata
    poll_duration_ms    SMALLINT             ENCODING DELTA
                            COMMENT 'SNMP poll duration in milliseconds',
    oid_count_polled    SMALLINT             ENCODING DELTA,
    poll_result         VARCHAR(10)          ENCODING RLE
                            COMMENT 'SUCCESS, TIMEOUT, PARTIAL, UNREACHABLE',

    ingested_at         TIMESTAMP   NOT NULL DEFAULT NOW() ENCODING DELTAVAL
)
ORDER BY device_id, poll_time
SEGMENTED BY HASH(device_id) ALL NODES KSAFE 1;

COMMENT ON TABLE perf_metrics.device_metrics IS
    'Per-device SNMP performance metrics — CPU, memory, temp. 5-min polls. ~300M rows/day at 1000 devices.';
--rollback DROP TABLE IF EXISTS perf_metrics.device_metrics;

-- ------------------------------------------------------------
-- Changeset 003: interface_metrics table
-- Per-interface metrics for each managed network interface.
-- Maps to SNMP IF-MIB and IF-MIB HC (high-capacity) counters.
-- Counters are stored as absolute SNMP values AND as deltas
-- (per-second rates) for immediate graphing.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-15-003 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create interface_metrics table — per-interface SNMP counters and utilization rates
CREATE TABLE perf_metrics.interface_metrics (
    -- Time dimension
    poll_time           TIMESTAMP   NOT NULL ENCODING DELTAVAL,
    poll_interval_sec   SMALLINT    NOT NULL DEFAULT 300 ENCODING RLE,

    -- Interface identity
    device_id           BIGINT      NOT NULL ENCODING RLE,
    interface_id        BIGINT      NOT NULL ENCODING RLE
                            COMMENT 'Matches srmdb.interface.interface_id',
    if_index            INTEGER     NOT NULL ENCODING DELTA,
    if_name             VARCHAR(255) NOT NULL ENCODING RLE,
    hostname            VARCHAR(255)         ENCODING RLE,
    site_code           VARCHAR(50)          ENCODING RLE,

    -- Operational status at poll time
    if_oper_status      TINYINT     NOT NULL ENCODING RLE
                            COMMENT '1=up, 2=down, 3=testing',
    if_speed_bps        BIGINT               ENCODING RLE
                            COMMENT 'ifHighSpeed × 1000000 for high-speed interfaces',

    -- Absolute SNMP counter values (HC = High Capacity 64-bit)
    in_octets_hc        BIGINT               ENCODING DELTAVAL
                            COMMENT 'ifHCInOctets — cumulative bytes received',
    out_octets_hc       BIGINT               ENCODING DELTAVAL
                            COMMENT 'ifHCOutOctets — cumulative bytes transmitted',
    in_unicast_pkts_hc  BIGINT               ENCODING DELTAVAL,
    out_unicast_pkts_hc BIGINT               ENCODING DELTAVAL,
    in_errors           BIGINT               ENCODING DELTAVAL,
    out_errors          BIGINT               ENCODING DELTAVAL,
    in_discards         BIGINT               ENCODING DELTAVAL,
    out_discards        BIGINT               ENCODING DELTAVAL,

    -- Derived per-second rates (computed during ingestion)
    in_bps              BIGINT               ENCODING DELTAVAL
                            COMMENT 'Bits per second ingress (in_octets_delta × 8 / interval)',
    out_bps             BIGINT               ENCODING DELTAVAL
                            COMMENT 'Bits per second egress',
    in_pps              FLOAT                ENCODING COMMONDELTA
                            COMMENT 'Packets per second ingress',
    out_pps             FLOAT                ENCODING COMMONDELTA,
    in_error_rate_pct   FLOAT                ENCODING COMMONDELTA
                            COMMENT 'in_errors_delta / in_unicast_pkts_delta × 100',
    out_error_rate_pct  FLOAT                ENCODING COMMONDELTA,

    -- Utilization (relative to ifSpeed)
    in_util_pct         FLOAT                ENCODING COMMONDELTA
                            COMMENT 'Ingress utilization: (in_bps / if_speed_bps) × 100',
    out_util_pct        FLOAT                ENCODING COMMONDELTA
                            COMMENT 'Egress utilization: (out_bps / if_speed_bps) × 100',

    -- SNMP counter metadata
    counter_wrapped     BOOLEAN     NOT NULL DEFAULT FALSE ENCODING RLE
                            COMMENT 'TRUE if SNMP counter wrapped during this interval (skip rate calculation)',
    poll_result         VARCHAR(10)          ENCODING RLE,
    ingested_at         TIMESTAMP   NOT NULL DEFAULT NOW() ENCODING DELTAVAL
)
ORDER BY device_id, interface_id, poll_time
SEGMENTED BY HASH(device_id, interface_id) ALL NODES KSAFE 1;

COMMENT ON TABLE perf_metrics.interface_metrics IS
    'Per-interface SNMP IF-MIB metrics — absolute counters and derived per-second rates. Core of NetOps bandwidth reporting.';
--rollback DROP TABLE IF EXISTS perf_metrics.interface_metrics;

-- ------------------------------------------------------------
-- Changeset 004: metric_aggregates table
-- Pre-computed rollups of device_metrics and interface_metrics
-- at 1-hour and 24-hour granularities.
-- Drives SLA reports, capacity planning dashboards, and
-- DX NetOps Operations Intelligence trend charts.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-15-004 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create metric_aggregates table — pre-computed hourly and daily metric rollups
CREATE TABLE perf_metrics.metric_aggregates (
    -- Time bucket
    agg_time            TIMESTAMP   NOT NULL ENCODING DELTAVAL
                            COMMENT 'Start of aggregation bucket (truncated to agg_interval)',
    agg_interval        VARCHAR(10) NOT NULL ENCODING RLE
                            COMMENT '1HOUR, 1DAY',

    -- Scope
    metric_type         VARCHAR(30) NOT NULL ENCODING RLE
                            COMMENT 'DEVICE_CPU, DEVICE_MEM, IFACE_IN_UTIL, IFACE_OUT_UTIL, IFACE_ERR',
    device_id           BIGINT      NOT NULL ENCODING RLE,
    interface_id        BIGINT               ENCODING RLE
                            COMMENT 'NULL for device-level metrics',
    hostname            VARCHAR(255)         ENCODING RLE,
    site_code           VARCHAR(50)          ENCODING RLE,
    device_type         VARCHAR(50)          ENCODING RLE,

    -- Statistical aggregates
    value_avg           FLOAT                ENCODING COMMONDELTA
                            COMMENT 'Average value over the aggregation bucket',
    value_min           FLOAT                ENCODING COMMONDELTA,
    value_max           FLOAT                ENCODING COMMONDELTA,
    value_p50           FLOAT                ENCODING COMMONDELTA
                            COMMENT 'Median (50th percentile)',
    value_p95           FLOAT                ENCODING COMMONDELTA
                            COMMENT '95th percentile — key SLA metric',
    value_p99           FLOAT                ENCODING COMMONDELTA,
    sample_count        INTEGER              ENCODING DELTAVAL
                            COMMENT 'Number of 5-minute samples in this bucket',
    missing_samples     SMALLINT             ENCODING DELTA
                            COMMENT 'Number of expected polls that returned TIMEOUT/UNREACHABLE',
    availability_pct    FLOAT                ENCODING COMMONDELTA
                            COMMENT '(sample_count / expected_count) × 100 — for SLA reporting',

    -- Threshold breach tracking
    warn_threshold_pct  FLOAT                ENCODING RLE
                            COMMENT 'Warning threshold at time of aggregation (from monitor policy)',
    crit_threshold_pct  FLOAT                ENCODING RLE,
    warn_breach_count   SMALLINT             ENCODING DELTA
                            COMMENT 'How many 5-min samples exceeded warn threshold',
    crit_breach_count   SMALLINT             ENCODING DELTA,
    total_breach_seconds INTEGER             ENCODING DELTAVAL
                            COMMENT 'Total seconds in CRITICAL state within this bucket',

    created_at          TIMESTAMP   NOT NULL DEFAULT NOW() ENCODING DELTAVAL
)
ORDER BY agg_interval, metric_type, device_id, agg_time
SEGMENTED BY HASH(device_id, metric_type, agg_interval) ALL NODES KSAFE 1;

COMMENT ON TABLE perf_metrics.metric_aggregates IS
    'Pre-computed hourly/daily metric rollups — drives SLA reporting, capacity planning, and trend analysis in DX NetOps OI';
--rollback DROP TABLE IF EXISTS perf_metrics.metric_aggregates;

-- ------------------------------------------------------------
-- Changeset 005: dashboard-optimized projection for interface utilization
-- Accelerates the most common Portal query:
--   "Show me average + peak utilization for all interfaces
--    on device X for the last 24 hours"
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-15-005 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create Vertica projection for Portal interface utilization trend queries
CREATE PROJECTION perf_metrics.interface_metrics_util_proj (
    poll_time,
    device_id,
    interface_id,
    if_name,
    hostname,
    site_code,
    in_util_pct,
    out_util_pct,
    in_bps,
    out_bps,
    if_oper_status
)
AS
SELECT
    poll_time,
    device_id,
    interface_id,
    if_name,
    hostname,
    site_code,
    in_util_pct,
    out_util_pct,
    in_bps,
    out_bps,
    if_oper_status
FROM perf_metrics.interface_metrics
ORDER BY device_id, interface_id, poll_time DESC
SEGMENTED BY HASH(device_id, interface_id) ALL NODES KSAFE 1;
--rollback DROP PROJECTION IF EXISTS perf_metrics.interface_metrics_util_proj;

-- ------------------------------------------------------------
-- Changeset 006: Site-level rollup projection for NOC dashboard
-- The NOC dashboard shows per-site utilization summary.
-- This projection pre-sorts by site_code for fast aggregation.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-15-006 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create Vertica projection for NOC site-level utilization summary
CREATE PROJECTION perf_metrics.device_metrics_site_proj (
    poll_time,
    site_code,
    device_id,
    hostname,
    device_type,
    cpu_util_pct,
    mem_util_pct,
    poll_result
)
AS
SELECT
    poll_time,
    site_code,
    device_id,
    hostname,
    device_type,
    cpu_util_pct,
    mem_util_pct,
    poll_result
FROM perf_metrics.device_metrics
ORDER BY site_code, poll_time DESC, device_id
SEGMENTED BY HASH(site_code, device_id) ALL NODES KSAFE 1;
--rollback DROP PROJECTION IF EXISTS perf_metrics.device_metrics_site_proj;
