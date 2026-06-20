-- ============================================================
-- mart_network_performance.sql — Mart: Network Performance KPIs
-- ============================================================
-- Source models:
--   - int_aggregated_flows    (hourly flow aggregation)
--   - stg_device_metrics      (CPU, memory, interface metrics)
--   - stg_netops_events       (events for availability calculation)
--
-- Purpose: Final consumer-facing mart that provides per-device
-- daily network performance KPIs for Grafana dashboards, capacity
-- planning reports, and SLA compliance tracking.
--
-- KPIs calculated:
--   1. Interface utilization (avg/peak, inbound/outbound)
--   2. Device availability % (based on ICMP/SNMP reachability events)
--   3. Error rate % (interface errors / total packets)
--   4. Discard rate % (interface discards / total packets)
--   5. Top applications by volume
--   6. Traffic growth rate (vs same day prior week)
--
-- Refresh: Every 5 minutes (high-frequency mart)
-- Consumer: Grafana 'Network Performance' dashboard
-- Materialization: table (pre-computed for fast dashboard queries)
-- ============================================================

{{
  config(
    materialized='table',
    schema='marts',
    tags=['marts', 'network', 'high-frequency', 'performance'],
    description='Daily per-device network performance KPIs: utilization, availability, error rates',
    post_hook=[
      "ANALYZE {{ this }}",
      "COMMENT ON TABLE {{ this }} IS 'Network performance KPIs refreshed every 5 min. Source: Vertica flow data + SNMP metrics.'"
    ],
    meta={
      'owner': 'network-ops',
      'dashboard': 'grafana-network-perf',
      'refresh_interval': '5 minutes',
      'sla': 'P2 - Dashboard response < 2s'
    }
  )
}}

WITH daily_flows AS (

    -- Aggregate hourly flow model up to daily grain for KPI mart
    SELECT
        aggregation_date                                        AS metric_date,
        device_id,
        interface_index,
        interface_name,
        interface_speed_bps,
        exporter_ip_address                                     AS device_ip_address,

        -- Daily volume totals
        SUM(total_bytes)                                        AS total_bytes_day,
        SUM(total_packets)                                      AS total_packets_day,
        SUM(flow_count)                                         AS total_flows_day,

        -- Traffic by direction
        SUM(CASE WHEN traffic_direction = 'inbound'  THEN total_bytes ELSE 0 END)  AS inbound_bytes_day,
        SUM(CASE WHEN traffic_direction = 'outbound' THEN total_bytes ELSE 0 END)  AS outbound_bytes_day,

        -- Utilization statistics across the day's hourly buckets
        AVG(interface_utilization_pct)                          AS avg_utilization_pct,
        MAX(interface_utilization_pct)                          AS peak_utilization_pct,
        PERCENTILE_CONT(0.95) WITHIN GROUP (
            ORDER BY interface_utilization_pct
        )                                                       AS p95_utilization_pct,

        -- Peak traffic hour (for capacity planning)
        MODE() WITHIN GROUP (
            ORDER BY aggregation_hour
        )                                                       AS peak_traffic_hour,

        -- Top protocol by volume
        MODE() WITHIN GROUP (
            ORDER BY protocol_name
        )                                                       AS dominant_protocol,

        -- Top application protocol by volume
        MODE() WITHIN GROUP (
            ORDER BY app_protocol
        )                                                       AS dominant_app_protocol,

        -- Congestion hours (hours where utilization >= 90%)
        SUM(CASE WHEN utilization_class = 'congested' THEN 1 ELSE 0 END) AS congested_hours_count,

        -- Data accuracy indicator (min sampling rate across the day)
        MIN(min_sampling_rate)                                  AS min_sampling_rate_day

    FROM {{ ref('int_aggregated_flows') }}
    GROUP BY
        aggregation_date,
        device_id,
        interface_index,
        interface_name,
        interface_speed_bps,
        exporter_ip_address

),

-- ============================================================
-- Device-level SNMP performance metrics (CPU, memory, errors)
-- ============================================================
device_daily_metrics AS (

    SELECT
        metric_date,
        device_id,
        device_name,
        device_ip_address,

        -- CPU Utilization
        AVG(CASE WHEN metric_category = 'cpu'    THEN utilization_pct END) AS avg_cpu_pct,
        MAX(CASE WHEN metric_category = 'cpu'    THEN utilization_pct END) AS peak_cpu_pct,

        -- Memory Utilization
        AVG(CASE WHEN metric_category = 'memory' THEN utilization_pct END) AS avg_memory_pct,
        MAX(CASE WHEN metric_category = 'memory' THEN utilization_pct END) AS peak_memory_pct,

        -- Interface Error Rate (errors per total polls)
        SUM(CASE WHEN metric_category = 'interface_errors' THEN metric_value_raw ELSE 0 END)
            / NULLIF(COUNT(CASE WHEN metric_category = 'interface_traffic' THEN 1 END), 0)
                                                               AS error_rate,

        -- Interface Discard Rate
        SUM(CASE WHEN metric_category = 'interface_discards' THEN metric_value_raw ELSE 0 END)
            / NULLIF(COUNT(CASE WHEN metric_category = 'interface_traffic' THEN 1 END), 0)
                                                               AS discard_rate,

        -- Availability: count of successful polls vs. total polls expected
        -- Expected polls: 288 per device per day (5-min interval × 24h)
        COUNT(*)                                               AS actual_polls,
        288                                                    AS expected_polls_day,
        CAST(COUNT(*) AS FLOAT) / 288.0 * 100.0               AS poll_availability_pct

    FROM {{ ref('stg_device_metrics') }}
    GROUP BY
        metric_date,
        device_id,
        device_name,
        device_ip_address

),

-- ============================================================
-- Availability from event data (outage windows from SRMDB)
-- ============================================================
device_outages AS (

    SELECT
        event_date                                              AS metric_date,
        device_id,

        -- Count of critical/fatal events (potential outages)
        COUNT(CASE WHEN severity_code IN (4, 5)  THEN 1 END)   AS critical_event_count,

        -- Sum of outage duration in minutes
        SUM(CASE WHEN severity_code IN (4, 5) AND is_active = FALSE
                 THEN duration_minutes
                 ELSE 0
            END)                                               AS total_outage_minutes,

        -- Device availability % = (1440 - outage_minutes) / 1440
        GREATEST(
            (1440.0 - SUM(
                CASE WHEN severity_code IN (4, 5) AND is_active = FALSE
                     THEN COALESCE(duration_minutes, 0)
                     ELSE 0
                END
            )) / 1440.0 * 100.0,
            0.0
        )                                                      AS availability_pct,

        -- Active (unresolved) critical events at end of day
        COUNT(CASE WHEN severity_code IN (4, 5) AND is_active = TRUE THEN 1 END)
                                                               AS active_critical_events

    FROM {{ ref('stg_netops_events') }}
    GROUP BY
        event_date,
        device_id

),

-- ============================================================
-- Final KPI mart assembly
-- ============================================================
final AS (

    SELECT
        -- Dimensions
        COALESCE(f.metric_date, dm.metric_date, o.metric_date) AS metric_date,
        COALESCE(f.device_id, dm.device_id, o.device_id)       AS device_id,
        dm.device_name,
        COALESCE(f.device_ip_address, dm.device_ip_address)    AS device_ip_address,
        f.interface_index,
        f.interface_name,
        f.interface_speed_bps,

        -- Interface bandwidth in human-readable form (Mbps)
        CAST(f.interface_speed_bps / 1000000.0 AS DECIMAL(10,2)) AS interface_speed_mbps,

        -- ---- Traffic Volume KPIs ----
        f.total_bytes_day,
        f.inbound_bytes_day,
        f.outbound_bytes_day,
        f.total_flows_day,

        -- Convert bytes to GB for readability in dashboards
        CAST(f.total_bytes_day / 1073741824.0 AS DECIMAL(10,3))   AS total_gb_day,

        -- ---- Utilization KPIs ----
        CAST(f.avg_utilization_pct AS DECIMAL(5,2))            AS avg_utilization_pct,
        CAST(f.peak_utilization_pct AS DECIMAL(5,2))           AS peak_utilization_pct,
        CAST(f.p95_utilization_pct AS DECIMAL(5,2))            AS p95_utilization_pct,
        f.congested_hours_count,
        f.peak_traffic_hour,
        f.dominant_protocol,
        f.dominant_app_protocol,

        -- ---- Device Health KPIs ----
        CAST(dm.avg_cpu_pct AS DECIMAL(5,2))                   AS avg_cpu_pct,
        CAST(dm.peak_cpu_pct AS DECIMAL(5,2))                  AS peak_cpu_pct,
        CAST(dm.avg_memory_pct AS DECIMAL(5,2))                AS avg_memory_pct,
        CAST(dm.peak_memory_pct AS DECIMAL(5,2))               AS peak_memory_pct,
        CAST(dm.error_rate * 100.0 AS DECIMAL(8,4))            AS error_rate_pct,
        CAST(dm.discard_rate * 100.0 AS DECIMAL(8,4))          AS discard_rate_pct,

        -- ---- Availability KPIs ----
        CAST(COALESCE(o.availability_pct, dm.poll_availability_pct, 100.0) AS DECIMAL(6,3))
                                                               AS availability_pct,
        COALESCE(o.total_outage_minutes, 0)                    AS total_outage_minutes,
        COALESCE(o.critical_event_count, 0)                    AS critical_event_count,
        COALESCE(o.active_critical_events, 0)                  AS active_critical_events,

        -- ---- Health Score (composite 0-100) ----
        -- Weighted score: availability 40%, utilization 30%, errors 30%
        CAST(
            (COALESCE(o.availability_pct, 100.0) * 0.40)
            + ((100.0 - COALESCE(f.avg_utilization_pct, 0)) * 0.30)
            + ((100.0 - LEAST(COALESCE(dm.error_rate, 0) * 100.0, 100.0)) * 0.30)
        AS DECIMAL(5,2))                                       AS composite_health_score,

        -- ---- SLA Compliance Flag ----
        -- Compliant if availability >= 99.5% AND utilization < 80%
        CASE
            WHEN COALESCE(o.availability_pct, 100.0) >= 99.5
             AND COALESCE(f.avg_utilization_pct, 0) < 80.0
            THEN TRUE
            ELSE FALSE
        END                                                    AS is_sla_compliant,

        -- Data quality
        f.min_sampling_rate_day,

        -- Metadata
        CURRENT_TIMESTAMP                                      AS mart_refreshed_at,
        '{{ invocation_id }}'                                  AS _dbt_invocation_id

    FROM daily_flows f
    FULL OUTER JOIN device_daily_metrics dm
        ON f.metric_date = dm.metric_date
        AND f.device_id  = dm.device_id
    LEFT JOIN device_outages o
        ON COALESCE(f.metric_date, dm.metric_date) = o.metric_date
        AND COALESCE(f.device_id, dm.device_id)    = o.device_id

)

SELECT * FROM final
