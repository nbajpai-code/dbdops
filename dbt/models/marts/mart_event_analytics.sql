-- ============================================================
-- mart_event_analytics.sql — Mart: Event & Alarm Analytics
-- ============================================================
-- Source models:
--   - stg_netops_events    (MySQL SRMDB: nm_event_actions)
--   - stg_device_metrics   (Vertica: for device context)
--
-- Purpose: Event analytics mart for NOC operations, SLA reporting,
-- and capacity planning. Provides:
--
--   1. MTTR (Mean Time to Resolution) by device, severity, event type
--   2. Alarm volume trends (hourly, daily, weekly)
--   3. Top offenders (devices generating most alarms)
--   4. Acknowledge rate and response time SLA tracking
--   5. Repeat event detection (same device, same type within 24h)
--   6. Event flap detection (rapid clear/re-raise cycles)
--
-- Refresh: Every 15 minutes
-- Consumer: Grafana 'Event Analytics' dashboard, NOC ops reports
-- Materialization: table
-- ============================================================

{{
  config(
    materialized='table',
    schema='marts',
    tags=['marts', 'events', 'medium-frequency', 'noc'],
    description='Event analytics mart: MTTR, alarm volumes, top offenders, acknowledge rates, flap detection',
    meta={
      'owner': 'noc-team',
      'dashboard': 'grafana-event-analytics',
      'refresh_interval': '15 minutes'
    }
  )
}}

WITH events AS (

    SELECT * FROM {{ ref('stg_netops_events') }}

),

-- ============================================================
-- Step 1: Per-event enrichment (MTTR, repeat, flap detection)
-- ============================================================
event_enriched AS (

    SELECT
        e.*,

        -- MTTR for resolved events (minutes between creation and clear)
        CASE
            WHEN e.event_cleared_at IS NOT NULL
            THEN e.duration_minutes
            ELSE NULL
        END AS mttr_minutes,

        -- Time to acknowledge (minutes from creation to acknowledgment)
        CASE
            WHEN e.acknowledged_at IS NOT NULL
            THEN TIMESTAMPDIFF(MINUTE, e.event_created_at, e.acknowledged_at)
            ELSE NULL
        END AS time_to_acknowledge_minutes,

        -- Repeat event flag: same device + event_type within 24h of creation
        -- Uses window function to check prior events on same device
        COUNT(*) OVER (
            PARTITION BY e.device_id, e.event_type_id
            ORDER BY e.event_created_at
            RANGE BETWEEN INTERVAL 24 HOUR PRECEDING AND CURRENT ROW
        ) - 1 AS prior_same_type_count_24h,

        -- Flap detection: events that were cleared and re-raised within 1 hour
        -- (device went from critical to clear and back to critical)
        LAG(e.event_cleared_at) OVER (
            PARTITION BY e.device_id, e.event_type_id
            ORDER BY e.event_created_at
        ) AS prev_cleared_at,

        -- Hour bucket for volume trend analysis
        DATE_TRUNC('hour', e.event_created_at)  AS event_hour,
        DAYOFWEEK(e.event_created_at)            AS day_of_week,   -- 1=Sun, 7=Sat
        HOUR(e.event_created_at)                 AS hour_of_day

    FROM events e

),

enriched_with_flags AS (

    SELECT
        *,

        -- Is this a repeat event (same type occurred in last 24h)?
        CASE WHEN prior_same_type_count_24h > 0 THEN TRUE ELSE FALSE END AS is_repeat_event,

        -- Is this a flap? Raised within 1 hour of previous clear
        CASE
            WHEN prev_cleared_at IS NOT NULL
             AND TIMESTAMPDIFF(MINUTE, prev_cleared_at, event_created_at) <= 60
            THEN TRUE
            ELSE FALSE
        END AS is_flapping

    FROM event_enriched

),

-- ============================================================
-- Step 2: Daily aggregation per device + event type
-- ============================================================
daily_event_summary AS (

    SELECT
        event_date                                             AS metric_date,
        device_id,
        event_type_id,
        event_type_name,
        severity_code,
        severity_label,
        itil_priority,
        source_component,

        -- Volume counts
        COUNT(*)                                               AS event_count,
        COUNT(CASE WHEN is_active = FALSE THEN 1 END)          AS resolved_count,
        COUNT(CASE WHEN is_active = TRUE  THEN 1 END)          AS active_count,
        COUNT(CASE WHEN is_acknowledged = 1 THEN 1 END)        AS acknowledged_count,

        -- Repeat and flap counts
        COUNT(CASE WHEN is_repeat_event = TRUE THEN 1 END)     AS repeat_event_count,
        COUNT(CASE WHEN is_flapping = TRUE     THEN 1 END)     AS flap_count,

        -- ServiceNow ticket linkage
        COUNT(CASE WHEN servicenow_ticket_id IS NOT NULL THEN 1 END) AS ticketed_count,

        -- MTTR statistics (only for resolved events)
        AVG(mttr_minutes)                                      AS avg_mttr_minutes,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY mttr_minutes)   AS median_mttr_minutes,
        PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY mttr_minutes)   AS p90_mttr_minutes,
        MAX(mttr_minutes)                                      AS max_mttr_minutes,

        -- Acknowledge response time
        AVG(time_to_acknowledge_minutes)                       AS avg_ack_time_minutes,
        PERCENTILE_CONT(0.9) WITHIN GROUP (
            ORDER BY time_to_acknowledge_minutes
        )                                                      AS p90_ack_time_minutes,

        -- Peak severity during the day
        MAX(severity_code)                                     AS max_severity_code

    FROM enriched_with_flags
    GROUP BY
        event_date,
        device_id,
        event_type_id,
        event_type_name,
        severity_code,
        severity_label,
        itil_priority,
        source_component

),

-- ============================================================
-- Step 3: Hourly volume trend (for sparklines in dashboard)
-- ============================================================
hourly_volume AS (

    SELECT
        event_date                          AS metric_date,
        device_id,
        severity_code,
        event_hour,
        hour_of_day,
        COUNT(*)                            AS hourly_event_count,
        COUNT(CASE WHEN severity_code >= 3 THEN 1 END) AS hourly_major_plus_count

    FROM enriched_with_flags
    GROUP BY
        event_date,
        device_id,
        severity_code,
        event_hour,
        hour_of_day

),

-- ============================================================
-- Step 4: Top offenders — devices with highest alarm volume
-- ============================================================
top_offenders AS (

    SELECT
        event_date                                             AS metric_date,
        device_id,
        COUNT(*)                                               AS total_events,
        COUNT(CASE WHEN severity_code >= 4 THEN 1 END)         AS critical_events,
        SUM(COALESCE(mttr_minutes, 0))                         AS total_downtime_minutes,
        RANK() OVER (
            PARTITION BY event_date
            ORDER BY COUNT(*) DESC
        )                                                      AS offender_rank

    FROM enriched_with_flags
    GROUP BY
        event_date,
        device_id

),

-- ============================================================
-- Step 5: SLA compliance per severity
-- ============================================================
-- ITIL-aligned MTTR SLA targets:
--   P1 (Fatal):    Resolution < 1 hour    (60 min)
--   P2 (Critical): Resolution < 4 hours   (240 min)
--   P3 (Major):    Resolution < 8 hours   (480 min)
--   P4 (Minor):    Resolution < 24 hours  (1440 min)
--   P5 (Normal):   Best effort
-- ============================================================
sla_compliance AS (

    SELECT
        event_date                                             AS metric_date,
        device_id,
        itil_priority,

        COUNT(CASE WHEN mttr_minutes IS NOT NULL THEN 1 END)   AS resolved_events,

        -- Events resolved within SLA target
        COUNT(CASE
            WHEN itil_priority = 'P1' AND mttr_minutes <= 60    THEN 1
            WHEN itil_priority = 'P2' AND mttr_minutes <= 240   THEN 1
            WHEN itil_priority = 'P3' AND mttr_minutes <= 480   THEN 1
            WHEN itil_priority = 'P4' AND mttr_minutes <= 1440  THEN 1
            WHEN itil_priority = 'P5'                           THEN 1
        END)                                                   AS within_sla_count,

        -- SLA compliance rate
        CAST(
            COUNT(CASE
                WHEN itil_priority = 'P1' AND mttr_minutes <= 60    THEN 1
                WHEN itil_priority = 'P2' AND mttr_minutes <= 240   THEN 1
                WHEN itil_priority = 'P3' AND mttr_minutes <= 480   THEN 1
                WHEN itil_priority = 'P4' AND mttr_minutes <= 1440  THEN 1
                WHEN itil_priority = 'P5'                           THEN 1
            END) AS FLOAT
        ) / NULLIF(COUNT(CASE WHEN mttr_minutes IS NOT NULL THEN 1 END), 0) * 100.0
                                                               AS sla_compliance_pct

    FROM enriched_with_flags
    WHERE mttr_minutes IS NOT NULL
    GROUP BY
        event_date,
        device_id,
        itil_priority

),

-- ============================================================
-- Final mart assembly
-- ============================================================
final AS (

    SELECT
        -- Dimensions
        d.metric_date,
        d.device_id,
        d.event_type_id,
        d.event_type_name,
        d.severity_code,
        d.severity_label,
        d.itil_priority,
        d.source_component,

        -- Offender rank (NULL if not in top 20 for the day)
        o.offender_rank,
        CASE WHEN o.offender_rank <= 10 THEN TRUE ELSE FALSE END AS is_top_10_offender,

        -- ---- Volume KPIs ----
        d.event_count,
        d.resolved_count,
        d.active_count,
        d.acknowledged_count,
        d.ticketed_count,
        d.repeat_event_count,
        d.flap_count,

        -- Acknowledgment rate %
        CAST(d.acknowledged_count AS FLOAT) / NULLIF(d.event_count, 0) * 100.0
                                                               AS ack_rate_pct,

        -- Auto-ticket rate % (events that generated ServiceNow tickets)
        CAST(d.ticketed_count AS FLOAT) / NULLIF(d.event_count, 0) * 100.0
                                                               AS ticket_rate_pct,

        -- Flap rate %
        CAST(d.flap_count AS FLOAT) / NULLIF(d.event_count, 0) * 100.0
                                                               AS flap_rate_pct,

        -- ---- MTTR KPIs ----
        CAST(d.avg_mttr_minutes AS DECIMAL(10,2))              AS avg_mttr_minutes,
        CAST(d.median_mttr_minutes AS DECIMAL(10,2))           AS median_mttr_minutes,
        CAST(d.p90_mttr_minutes AS DECIMAL(10,2))              AS p90_mttr_minutes,
        CAST(d.max_mttr_minutes AS DECIMAL(10,2))              AS max_mttr_minutes,
        CAST(d.avg_mttr_minutes / 60.0 AS DECIMAL(8,2))        AS avg_mttr_hours,

        -- ---- Acknowledge Response Time ----
        CAST(d.avg_ack_time_minutes AS DECIMAL(10,2))          AS avg_ack_time_minutes,
        CAST(d.p90_ack_time_minutes AS DECIMAL(10,2))          AS p90_ack_time_minutes,

        -- ---- SLA Compliance ----
        s.within_sla_count,
        CAST(s.sla_compliance_pct AS DECIMAL(5,2))             AS sla_compliance_pct,

        -- ---- Max severity for the period ----
        d.max_severity_code,

        -- Metadata
        CURRENT_TIMESTAMP                                      AS mart_refreshed_at,
        '{{ invocation_id }}'                                  AS _dbt_invocation_id

    FROM daily_event_summary d
    LEFT JOIN top_offenders o
        ON d.metric_date = o.metric_date
        AND d.device_id  = o.device_id
    LEFT JOIN sla_compliance s
        ON d.metric_date    = s.metric_date
        AND d.device_id     = s.device_id
        AND d.itil_priority = s.itil_priority

)

SELECT * FROM final
