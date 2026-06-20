-- ============================================================
-- stg_network_flows.sql — Staging: Network Flow Data (Vertica)
-- ============================================================
-- Source table: netops_analytics.dc_netflow_records
--
-- Purpose: Parse and normalize raw NetFlow/IPFIX records stored
-- in Vertica. DX NetOps Flow ingests flow data from network
-- devices via the Flow Analysis component, which decodes
-- NetFlow v5/v9 and IPFIX records and loads them into Vertica
-- via Kafka → Vertica Kafka Scheduler integration.
--
-- Vertica is ideal for this workload due to:
--   - Columnar storage: fast aggregations on flow_bytes, packets
--   - MPP architecture: parallel query across flow data nodes
--   - Partition pruning on flow_start_time (daily partitions)
--   - Native compression reduces 10:1 typical flow storage
--
-- Transformations applied:
--   1. Normalize IP addresses (handle IPv4-mapped IPv6)
--   2. Resolve protocol numbers → names (TCP=6, UDP=17, ICMP=1)
--   3. Classify traffic direction (inbound/outbound/internal)
--   4. Cast and validate port numbers
--   5. Add derived rate columns (bytes_per_second, packets_per_second)
--   6. Filter: minimum packet threshold to remove stale/corrupt flows
--
-- Materialization: view
-- ============================================================

{{
  config(
    materialized='view',
    schema='staging',
    tags=['staging', 'vertica', 'netflow', 'flows'],
    description='Parsed and normalized NetFlow/IPFIX records from Vertica dc_netflow_records',
    meta={
      'source_system': 'vertica_netops',
      'data_sensitivity': 'internal',
      'retention_days': 90
    }
  )
}}

WITH raw_flows AS (

    SELECT *
    FROM {{ source('vertica_netops', 'dc_netflow_records') }}
    WHERE
        -- Partition pruning: only process flows within retention window
        -- Vertica uses flow_start_time for range partitioning
        flow_start_time >= CURRENT_TIMESTAMP - INTERVAL '{{ var("flow_retention_days", 90) }} days'

        -- Filter out incomplete/corrupt flow records
        -- Flow collector marks incomplete records with status_code = -1
        AND status_code != -1

        -- Minimum packet threshold: ignore single-packet noise flows
        AND packet_count >= {{ var('min_flow_packets', 10) }}

),

-- ============================================================
-- Step 1: Normalize IP addresses
-- ============================================================
-- Vertica stores IPs as VARCHAR. Some exporters send
-- IPv4-mapped IPv6 addresses (::ffff:192.168.1.1).
-- We normalize all to standard dotted-decimal IPv4 format.
-- ============================================================
normalized_ips AS (

    SELECT
        -- Flow identification
        flow_id,
        exporter_id,           -- ID of the network device exporting flows
        exporter_ip,           -- IP of the flow exporter (router/switch)
        interface_index,       -- SNMP ifIndex of the exporting interface

        -- Source IP normalization
        CASE
            WHEN src_ip LIKE '::ffff:%'
            THEN SUBSTR(src_ip, 8)              -- Strip IPv4-mapped IPv6 prefix
            WHEN src_ip LIKE '0.0.0.0'
            THEN NULL                           -- Invalid source
            ELSE src_ip
        END AS src_ip_address,

        -- Destination IP normalization
        CASE
            WHEN dst_ip LIKE '::ffff:%'
            THEN SUBSTR(dst_ip, 8)
            WHEN dst_ip LIKE '0.0.0.0'
            THEN NULL
            ELSE dst_ip
        END AS dst_ip_address,

        -- Port numbers (0–65535; 0 = no port for ICMP)
        CASE
            WHEN src_port BETWEEN 0 AND 65535 THEN src_port
            ELSE NULL
        END AS src_port,

        CASE
            WHEN dst_port BETWEEN 0 AND 65535 THEN dst_port
            ELSE NULL
        END AS dst_port,

        -- Protocol (stored as integer per IANA assignment)
        ip_protocol,

        -- Flow volume metrics
        byte_count,
        packet_count,

        -- Flow timing
        flow_start_time,
        flow_end_time,

        -- TCP flags (bitmask: FIN=1, SYN=2, RST=4, PSH=8, ACK=16, URG=32)
        tcp_flags,

        -- DSCP/ToS for QoS analysis
        tos_byte,

        -- BGP AS numbers for inter-AS flow analysis
        src_as_number,
        dst_as_number,

        -- Sampling rate applied by the exporter (1 = no sampling)
        -- Actual bytes = byte_count * sampling_rate
        COALESCE(sampling_rate, 1) AS sampling_rate,

        -- Vertica ingestion metadata
        record_inserted_at

    FROM raw_flows

),

-- ============================================================
-- Step 2: Protocol enrichment and traffic classification
-- ============================================================
enriched AS (

    SELECT
        n.*,

        -- Protocol name resolution (IANA well-known protocol numbers)
        CASE n.ip_protocol
            WHEN 1  THEN 'ICMP'
            WHEN 2  THEN 'IGMP'
            WHEN 6  THEN 'TCP'
            WHEN 17 THEN 'UDP'
            WHEN 41 THEN 'IPv6'
            WHEN 47 THEN 'GRE'
            WHEN 50 THEN 'ESP'
            WHEN 89 THEN 'OSPF'
            WHEN 103 THEN 'PIM'
            ELSE 'OTHER-' || CAST(n.ip_protocol AS VARCHAR(5))
        END AS protocol_name,

        -- Application classification based on well-known destination ports
        -- Helps identify traffic types for capacity planning
        CASE
            WHEN n.dst_port IN (80, 8080, 8443)        THEN 'HTTP'
            WHEN n.dst_port IN (443, 8443)             THEN 'HTTPS'
            WHEN n.dst_port = 22                        THEN 'SSH'
            WHEN n.dst_port = 25                        THEN 'SMTP'
            WHEN n.dst_port IN (53)                     THEN 'DNS'
            WHEN n.dst_port IN (161, 162)               THEN 'SNMP'
            WHEN n.dst_port IN (514)                    THEN 'SYSLOG'
            WHEN n.dst_port IN (2055, 2056, 9996)       THEN 'NETFLOW'
            WHEN n.dst_port IN (5432)                   THEN 'POSTGRESQL'
            WHEN n.dst_port IN (3306)                   THEN 'MYSQL'
            WHEN n.dst_port IN (5433)                   THEN 'VERTICA'
            WHEN n.dst_port IN (9092)                   THEN 'KAFKA'
            WHEN n.ip_protocol = 1                      THEN 'ICMP'
            ELSE 'UNKNOWN'
        END AS app_protocol,

        -- Traffic direction classification
        -- Uses RFC 1918 private ranges as "internal" definition
        CASE
            WHEN n.src_ip_address LIKE '10.%'
              OR n.src_ip_address LIKE '192.168.%'
              OR n.src_ip_address LIKE '172.1[6-9].%'
              OR n.src_ip_address LIKE '172.2[0-9].%'
              OR n.src_ip_address LIKE '172.3[0-1].%'
            THEN
                CASE
                    WHEN n.dst_ip_address LIKE '10.%'
                      OR n.dst_ip_address LIKE '192.168.%'
                    THEN 'internal'
                    ELSE 'outbound'
                END
            ELSE 'inbound'
        END AS traffic_direction,

        -- Extrapolated actual bytes (adjust for sampling)
        CAST(n.byte_count * n.sampling_rate AS BIGINT) AS actual_bytes,
        CAST(n.packet_count * n.sampling_rate AS BIGINT) AS actual_packets,

        -- Flow duration in seconds
        EXTRACT(EPOCH FROM (n.flow_end_time - n.flow_start_time)) AS flow_duration_seconds,

        -- Bytes per second rate (safe division: avoid divide-by-zero)
        CASE
            WHEN EXTRACT(EPOCH FROM (n.flow_end_time - n.flow_start_time)) > 0
            THEN CAST(n.byte_count AS FLOAT) /
                 EXTRACT(EPOCH FROM (n.flow_end_time - n.flow_start_time))
            ELSE CAST(n.byte_count AS FLOAT)
        END AS bytes_per_second,

        -- Date/hour partition helpers for GROUP BY in aggregation models
        DATE(n.flow_start_time) AS flow_date,
        DATE_TRUNC('hour', n.flow_start_time) AS flow_hour,

        -- Metadata columns
        'vertica_netops'           AS _source_system,
        CURRENT_TIMESTAMP          AS _loaded_at,
        '{{ invocation_id }}'      AS _dbt_invocation_id

    FROM normalized_ips n

),

-- ============================================================
-- Step 3: Final validation filter
-- ============================================================
final AS (

    SELECT *
    FROM enriched
    WHERE
        -- Both IPs must be valid after normalization
        src_ip_address IS NOT NULL
        AND dst_ip_address IS NOT NULL

        -- Duration must be non-negative
        AND flow_duration_seconds >= 0

        -- Sanity check: at least 1 byte
        AND byte_count > 0

)

SELECT * FROM final
