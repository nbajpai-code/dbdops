-- ============================================================
-- int_aggregated_flows.sql — Intermediate: Hourly Flow Aggregation
-- ============================================================
-- Source models:
--   - stg_network_flows    (Vertica: NetFlow/IPFIX records)
--   - stg_device_metrics   (Vertica: interface speed/utilization)
--
-- Purpose: Aggregate raw per-flow records into hourly summaries
-- grouped by source IP, destination IP, protocol, and exporting
-- device interface. This ephemeral model is the core aggregation
-- layer that feeds both mart_network_performance and mart_flow_summary.
--
-- Why ephemeral (not a view or table)?
--   - This CTE is injected inline into downstream mart queries
--   - Avoids creating an intermediate table in Vertica that would
--     duplicate already-compressed columnar data
--   - Vertica's query optimizer handles the CTE efficiently due
--     to its MPP architecture — parallel aggregation across nodes
--
-- Key aggregations:
--   - Total bytes/packets per (src, dst, protocol, hour, interface)
--   - Unique flow count (distinct conversations)
--   - Peak traffic rate within the hour
--   - Interface utilization percentage
--
-- Materialization: ephemeral (CTE)
-- ============================================================

{{
  config(
    materialized='ephemeral',
    tags=['intermediate', 'netflow', 'aggregation'],
    description='Hourly network flow aggregations with interface utilization, joined to device dimension'
  )
}}

WITH flows AS (

    -- Reference the staging model (will be inlined as CTE by dbt)
    SELECT * FROM {{ ref('stg_network_flows') }}

),

device_metrics AS (

    -- Interface capacity from device metrics staging model
    -- We need the interface speed to compute utilization %
    SELECT
        device_id,
        interface_index,
        interface_name,
        interface_speed_bps,
        -- Get the most recent speed reading per interface per hour
        -- (speed rarely changes, but pick latest to handle reconfigs)
        ROW_NUMBER() OVER (
            PARTITION BY device_id, interface_index, DATE_TRUNC('hour', polled_at)
            ORDER BY polled_at DESC
        ) AS rn,
        DATE_TRUNC('hour', polled_at) AS metric_hour

    FROM {{ ref('stg_device_metrics') }}
    WHERE
        metric_category = 'interface_traffic'
        AND interface_index IS NOT NULL

),

-- Deduplicate device metrics to one row per (device, interface, hour)
latest_interface_speeds AS (

    SELECT
        device_id,
        interface_index,
        interface_name,
        interface_speed_bps,
        metric_hour
    FROM device_metrics
    WHERE rn = 1

),

-- ============================================================
-- Core aggregation: hourly rollup per (src, dst, protocol, interface)
-- ============================================================
hourly_flow_aggregation AS (

    SELECT
        -- Time grain
        f.flow_hour                                           AS aggregation_hour,
        f.flow_date                                           AS aggregation_date,

        -- Flow exporter (the network device reporting flows)
        f.exporter_id,
        f.exporter_ip                                         AS exporter_ip_address,
        f.interface_index,

        -- Traffic endpoints
        f.src_ip_address,
        f.dst_ip_address,

        -- Protocol and application classification
        f.protocol_name,
        f.app_protocol,
        f.traffic_direction,

        -- BGP AS context for WAN traffic analysis
        f.src_as_number,
        f.dst_as_number,

        -- ---- Volume Aggregations ----

        -- Total actual bytes (sampling-rate adjusted)
        SUM(f.actual_bytes)                                   AS total_bytes,

        -- Total actual packets
        SUM(f.actual_packets)                                 AS total_packets,

        -- Distinct flow count (unique src/dst/port conversations)
        COUNT(DISTINCT f.flow_id)                             AS flow_count,

        -- ---- Rate Calculations ----

        -- Average bytes per second across all flows in this group/hour
        AVG(f.bytes_per_second)                               AS avg_bytes_per_second,

        -- Peak bytes per second (for burst detection)
        MAX(f.bytes_per_second)                               AS peak_bytes_per_second,

        -- ---- Duration Statistics ----

        AVG(f.flow_duration_seconds)                          AS avg_flow_duration_seconds,
        MAX(f.flow_duration_seconds)                          AS max_flow_duration_seconds,

        -- ---- Port Statistics ----
        -- Capture the most common destination port for this src/dst pair
        -- Used in application protocol identification
        MODE() WITHIN GROUP (ORDER BY f.dst_port)             AS most_common_dst_port,

        -- ---- Quality Metrics ----
        -- Minimum sampling rate in this group (lower = less accurate)
        MIN(f.sampling_rate)                                  AS min_sampling_rate

    FROM flows f
    GROUP BY
        f.flow_hour,
        f.flow_date,
        f.exporter_id,
        f.exporter_ip,
        f.interface_index,
        f.src_ip_address,
        f.dst_ip_address,
        f.protocol_name,
        f.app_protocol,
        f.traffic_direction,
        f.src_as_number,
        f.dst_as_number

),

-- ============================================================
-- Join aggregated flows with device dimension for interface context
-- ============================================================
flows_with_interface AS (

    SELECT
        agg.*,

        -- Interface metadata from device metrics dimension
        lis.device_id,
        lis.interface_name,
        lis.interface_speed_bps,

        -- Interface utilization: aggregated throughput vs line rate
        -- Formula: (bits transmitted in 1 hour) / (line rate × 3600 seconds)
        CASE
            WHEN lis.interface_speed_bps > 0 AND lis.interface_speed_bps IS NOT NULL
            THEN LEAST(
                    (agg.total_bytes * 8.0) / (lis.interface_speed_bps * 3600.0) * 100,
                    100.0
                 )
            ELSE NULL
        END AS interface_utilization_pct,

        -- Traffic classification: is this interface congested?
        CASE
            WHEN lis.interface_speed_bps > 0
              AND ((agg.total_bytes * 8.0) / (lis.interface_speed_bps * 3600.0) * 100) >= 90
            THEN 'congested'
            WHEN lis.interface_speed_bps > 0
              AND ((agg.total_bytes * 8.0) / (lis.interface_speed_bps * 3600.0) * 100) >= 70
            THEN 'high'
            WHEN lis.interface_speed_bps > 0
              AND ((agg.total_bytes * 8.0) / (lis.interface_speed_bps * 3600.0) * 100) >= 40
            THEN 'medium'
            ELSE 'low'
        END AS utilization_class

    FROM hourly_flow_aggregation agg
    LEFT JOIN latest_interface_speeds lis
        ON  agg.exporter_id    = lis.device_id
        AND agg.interface_index = lis.interface_index
        AND agg.aggregation_hour = lis.metric_hour

)

SELECT * FROM flows_with_interface
