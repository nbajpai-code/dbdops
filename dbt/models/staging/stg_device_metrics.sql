-- ============================================================
-- stg_device_metrics.sql — Staging: Device Performance Metrics
-- ============================================================
-- Source table: netops_analytics.dc_device_metrics
--              (Vertica — polled via SNMP by CA Performance Mgmt)
--
-- Purpose: Standardize raw device performance metrics from
-- DX NetOps Performance Management. Metrics are collected via
-- SNMP polling (5-minute intervals by default) and streamed to
-- Vertica via the DX NetOps data pipeline.
--
-- Common metric families:
--   - CPU utilization (sysDescr, hrProcessorLoad MIB)
--   - Memory utilization (hrStorageUsed/hrStorageSize)
--   - Interface traffic (ifInOctets, ifOutOctets, ifSpeed)
--   - Interface errors (ifInErrors, ifOutErrors)
--   - Interface discards (ifInDiscards, ifOutDiscards)
--   - Ping response time and availability
--   - Custom OID metrics (user-defined in CA PM)
--
-- Transformations:
--   1. Parse metric_name into category/subcategory
--   2. Normalize metric values to standard units
--   3. Calculate utilization percentages where applicable
--   4. Detect out-of-range values (threshold crossing alerts)
--   5. Add device dimension join keys
--
-- Materialization: view
-- ============================================================

{{
  config(
    materialized='view',
    schema='staging',
    tags=['staging', 'vertica', 'metrics', 'performance'],
    description='Standardized device performance metrics from Vertica dc_device_metrics (SNMP polls)',
    meta={
      'source_system': 'vertica_netops',
      'poll_interval_seconds': 300,
      'retention_days': 90
    }
  )
}}

WITH raw_metrics AS (

    SELECT *
    FROM {{ source('vertica_netops', 'dc_device_metrics') }}
    WHERE
        -- Partition pruning: align with flow retention for consistent joins
        poll_time >= CURRENT_TIMESTAMP - INTERVAL '{{ var("flow_retention_days", 90) }} days'

        -- Exclude records with invalid poll status
        -- status: 0=OK, 1=SNMP_TIMEOUT, 2=SNMP_ERROR, 3=AGENT_DOWN
        AND poll_status = 0

        -- Exclude metrics with NULL or negative values (sensor read errors)
        AND metric_value IS NOT NULL
        AND metric_value >= 0

),

-- ============================================================
-- Step 1: Rename columns to consistent standards
-- ============================================================
renamed AS (

    SELECT
        -- Record identifier
        CAST(metric_record_id AS BIGINT)                  AS metric_record_id,

        -- Device reference (foreign key to device dimension)
        CAST(device_id AS INTEGER)                         AS device_id,
        CAST(device_name AS VARCHAR(255))                  AS device_name,
        CAST(device_ip AS VARCHAR(15))                     AS device_ip_address,

        -- Interface context (NULL for device-level metrics like CPU)
        NULLIF(CAST(if_index AS INTEGER), 0)               AS interface_index,
        NULLIF(CAST(if_name AS VARCHAR(100)), '')           AS interface_name,
        NULLIF(CAST(if_descr AS VARCHAR(255)), '')          AS interface_description,

        -- Interface capacity (bits per second from ifSpeed/ifHighSpeed MIB)
        -- Critical for calculating utilization percentage
        CAST(if_speed_bps AS BIGINT)                       AS interface_speed_bps,

        -- Metric identity
        CAST(metric_name AS VARCHAR(100))                  AS metric_name,
        CAST(metric_type AS VARCHAR(50))                   AS metric_type,
        CAST(metric_oid AS VARCHAR(255))                   AS snmp_oid,

        -- Raw metric value and unit from SNMP poll
        CAST(metric_value AS FLOAT)                        AS metric_value_raw,
        CAST(metric_unit AS VARCHAR(20))                   AS metric_unit,

        -- Baseline and threshold values (configured in CA PM)
        CAST(threshold_warning AS FLOAT)                   AS threshold_warning,
        CAST(threshold_critical AS FLOAT)                  AS threshold_critical,
        CAST(baseline_value AS FLOAT)                      AS baseline_value,

        -- Poll timing
        CAST(poll_time AS TIMESTAMP)                        AS polled_at,
        CAST(poll_duration_ms AS INTEGER)                   AS poll_duration_ms,

        -- Agent/poller that collected this metric
        CAST(collector_id AS INTEGER)                       AS collector_id,
        CAST(collector_host AS VARCHAR(100))               AS collector_hostname

    FROM raw_metrics

),

-- ============================================================
-- Step 2: Categorize metrics and compute normalized values
-- ============================================================
categorized AS (

    SELECT
        r.*,

        -- Parse metric category from metric_name convention
        -- DX NetOps uses naming like: "Interface_Traffic_In", "CPU_Utilization"
        CASE
            WHEN r.metric_name LIKE 'CPU%'                  THEN 'cpu'
            WHEN r.metric_name LIKE 'Memory%'               THEN 'memory'
            WHEN r.metric_name LIKE 'Interface_Traffic%'    THEN 'interface_traffic'
            WHEN r.metric_name LIKE 'Interface_Error%'      THEN 'interface_errors'
            WHEN r.metric_name LIKE 'Interface_Discard%'    THEN 'interface_discards'
            WHEN r.metric_name LIKE 'Ping%'                 THEN 'availability'
            WHEN r.metric_name LIKE 'Disk%'                 THEN 'disk'
            WHEN r.metric_name LIKE 'Temperature%'          THEN 'environment'
            WHEN r.metric_name LIKE 'Fan%'                  THEN 'environment'
            WHEN r.metric_name LIKE 'Power%'                THEN 'environment'
            ELSE 'custom'
        END AS metric_category,

        -- Traffic direction for interface metrics
        CASE
            WHEN r.metric_name LIKE '%_In%'  THEN 'inbound'
            WHEN r.metric_name LIKE '%_Out%' THEN 'outbound'
            ELSE NULL
        END AS traffic_direction,

        -- Normalize metric value to standard units
        -- Interface traffic: convert from bytes/s to bits/s if needed
        CASE
            WHEN r.metric_name LIKE 'Interface_Traffic%' AND r.metric_unit = 'Bytes/s'
            THEN r.metric_value_raw * 8  -- bytes/s → bits/s
            ELSE r.metric_value_raw
        END AS metric_value_normalized,

        -- Standard unit after normalization
        CASE
            WHEN r.metric_name LIKE 'Interface_Traffic%' AND r.metric_unit = 'Bytes/s'
            THEN 'bps'
            ELSE r.metric_unit
        END AS metric_unit_normalized,

        -- Utilization percentage calculation
        -- For interface traffic: (bits/s / interface_speed) * 100
        -- For CPU/Memory: value is already a percentage from SNMP
        CASE
            WHEN r.metric_name LIKE 'Interface_Traffic%'
              AND r.interface_speed_bps > 0
            THEN LEAST(
                    CAST(r.metric_value_raw * 8 AS FLOAT) / r.interface_speed_bps * 100,
                    100.0
                 )
            WHEN r.metric_category IN ('cpu', 'memory')
              OR r.metric_name LIKE 'CPU%'
              OR r.metric_name LIKE 'Memory%'
            THEN LEAST(r.metric_value_raw, 100.0)   -- already a percentage
            ELSE NULL
        END AS utilization_pct,

        -- Threshold breach classification
        CASE
            WHEN r.metric_value_raw >= r.threshold_critical THEN 'critical'
            WHEN r.metric_value_raw >= r.threshold_warning  THEN 'warning'
            WHEN r.metric_value_raw < r.threshold_warning   THEN 'normal'
            ELSE 'unknown'
        END AS threshold_status,

        -- Deviation from baseline (for anomaly detection)
        CASE
            WHEN r.baseline_value > 0
            THEN ((r.metric_value_raw - r.baseline_value) / r.baseline_value) * 100
            ELSE NULL
        END AS pct_deviation_from_baseline,

        -- Time partitioning for aggregation models
        DATE(r.polled_at)                     AS metric_date,
        DATE_TRUNC('hour', r.polled_at)       AS metric_hour,
        EXTRACT(HOUR FROM r.polled_at)        AS hour_of_day,

        -- Metadata
        'vertica_netops'         AS _source_system,
        CURRENT_TIMESTAMP        AS _loaded_at,
        '{{ invocation_id }}'    AS _dbt_invocation_id

    FROM renamed r

),

-- ============================================================
-- Step 3: Final output with data quality filters
-- ============================================================
final AS (

    SELECT *
    FROM categorized
    WHERE
        -- Utilization must be between 0 and 100 (after normalization)
        (utilization_pct IS NULL OR utilization_pct BETWEEN 0 AND 100)

        -- Poll duration sanity check: exclude timed-out polls stored incorrectly
        AND (poll_duration_ms IS NULL OR poll_duration_ms < 30000)

        -- Exclude physically down interfaces (speed = 0 breaks utilization calc)
        AND NOT (metric_category = 'interface_traffic' AND interface_speed_bps = 0)

)

SELECT * FROM final
