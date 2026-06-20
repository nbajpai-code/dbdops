-- liquibase formatted sql
-- ============================================================
-- DX NetOps Flow Analytics Tables — Vertica 23.x
-- ============================================================
-- Vertica is the high-performance columnar MPP (Massively
-- Parallel Processing) database used by DX NetOps for:
--
--   • NetOps Flow: Ingestion of NetFlow v5/v9, IPFIX, sFlow
--   • Real-time and historical traffic analytics
--   • Top-N talkers, application fingerprinting
--   • Bandwidth utilization trend analysis
--
-- Vertica-specific considerations in this changelog:
--
--   SEGMENTED BY HASH: Distributes rows across nodes using
--     the specified column(s) for parallel query execution.
--     Choose high-cardinality columns that are commonly used
--     in WHERE and JOIN clauses.
--
--   UNSEGMENTED: Tables replicated to all nodes. Use only for
--     small dimension/lookup tables (< 1 million rows).
--     Avoids data redistribution during joins.
--
--   KSAFE: Number of node failures a projection can tolerate.
--     KSAFE(1) = can lose 1 node without data loss.
--     Default for production Vertica clusters.
--
--   PROJECTION: Physical storage structure in Vertica. Each
--     table has at least one superprojection (all columns).
--     Additional projections optimize specific query patterns.
--
--   ORDER BY in CREATE TABLE: Sets the sort order within
--     projections (merge-tree-like). Crucial for range queries
--     on time-series data.
--
-- NOTE: Vertica DDL is non-transactional. Liquibase changesets
-- for Vertica use runInTransaction:false. Rollback scripts
-- are explicit DROP statements, not automatic.
-- ============================================================

-- ------------------------------------------------------------
-- Changeset 001: Create netops_flow schema
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-10-001 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create netops_flow schema for DX NetOps Flow analytics
CREATE SCHEMA IF NOT EXISTS netops_flow;
--rollback DROP SCHEMA IF EXISTS netops_flow CASCADE;

-- ------------------------------------------------------------
-- Changeset 002: network_flows table
-- Core fact table storing raw/summarized NetFlow records.
-- Receives data from the DX NetOps Flow Collector via Kafka.
--
-- Volume estimate: 5M–50M rows/day for a 1000-device network.
-- Retention: 90 days raw, 2 years aggregated.
--
-- Segmented by src_ip XOR dst_ip hash for balanced distribution
-- across all Vertica cluster nodes.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-10-002 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create network_flows table — raw NetFlow/IPFIX records (columnar, segmented by IP hash)
CREATE TABLE netops_flow.network_flows (
    -- Time dimension — Vertica epoch seconds for efficient range scans
    flow_start_time     TIMESTAMP NOT NULL   ENCODING DELTAVAL
                            COMMENT 'Flow start time (UTC) — used for partition pruning and range queries',
    flow_end_time       TIMESTAMP NOT NULL   ENCODING DELTAVAL,
    flow_duration_ms    INTEGER              ENCODING DELTA,

    -- Network layer (Layer 3)
    src_ip              VARCHAR(45) NOT NULL ENCODING RLE
                            COMMENT 'Source IP address (IPv4 dotted-decimal or IPv6)',
    dst_ip              VARCHAR(45) NOT NULL ENCODING RLE,
    src_prefix          VARCHAR(50)          ENCODING RLE
                            COMMENT 'BGP source prefix (CIDR) — from routing table lookup',
    dst_prefix          VARCHAR(50)          ENCODING RLE,
    protocol            SMALLINT    NOT NULL ENCODING RLE
                            COMMENT 'IP protocol number: 6=TCP, 17=UDP, 1=ICMP, 47=GRE',
    ip_version          TINYINT     NOT NULL DEFAULT 4 ENCODING RLE,

    -- Transport layer (Layer 4)
    src_port            INTEGER              ENCODING DELTA
                            COMMENT 'Source port (0 for ICMP)',
    dst_port            INTEGER              ENCODING DELTA
                            COMMENT 'Destination port — used for application identification',
    tcp_flags           SMALLINT             ENCODING RLE,

    -- Traffic volumes
    bytes_in            BIGINT      NOT NULL ENCODING DELTAVAL
                            COMMENT 'Bytes from src to dst',
    bytes_out           BIGINT      NOT NULL ENCODING DELTAVAL
                            COMMENT 'Bytes from dst to src (symmetric flow)',
    packets_in          BIGINT      NOT NULL ENCODING DELTAVAL,
    packets_out         BIGINT      NOT NULL ENCODING DELTAVAL,

    -- Network device context
    exporter_ip         VARCHAR(45) NOT NULL ENCODING RLE
                            COMMENT 'IP of the router/switch exporting this flow',
    exporter_device_id  BIGINT               ENCODING RLE
                            COMMENT 'FK reference → srmdb.device.device_id (cross-DB lookup)',
    input_interface_id  INTEGER              ENCODING RLE
                            COMMENT 'SNMP ifIndex of ingress interface on the exporter',
    output_interface_id INTEGER              ENCODING RLE
                            COMMENT 'SNMP ifIndex of egress interface on the exporter',

    -- Application and policy context
    application_id      INTEGER              ENCODING RLE
                            COMMENT 'DPI application fingerprint ID (references app_fingerprints)',
    application_name    VARCHAR(100)         ENCODING RLE
                            COMMENT 'Resolved application name (HTTP, HTTPS, Zoom, Backup, etc.)',
    dscp                SMALLINT             ENCODING RLE
                            COMMENT 'DSCP / QoS marking',
    flow_type           VARCHAR(20)          ENCODING RLE
                            COMMENT 'NETFLOW_V5, NETFLOW_V9, IPFIX, SFLOW',

    -- BGP / routing
    src_as_number       INTEGER              ENCODING DELTA
                            COMMENT 'Source BGP Autonomous System Number',
    dst_as_number       INTEGER              ENCODING DELTA,

    -- Data quality
    is_sampled          BOOLEAN     NOT NULL DEFAULT FALSE ENCODING RLE
                            COMMENT 'TRUE if this flow is a sample (sFlow); bytes/packets are extrapolated',
    sample_rate         INTEGER              ENCODING DELTA
                            COMMENT 'Sampling rate: 1=every packet, 1000=1 in 1000',
    ingested_at         TIMESTAMP   NOT NULL DEFAULT NOW() ENCODING DELTAVAL
                            COMMENT 'Timestamp when this record was inserted into Vertica'
)
ORDER BY exporter_ip, flow_start_time, src_ip, dst_ip
SEGMENTED BY HASH(src_ip, dst_ip, exporter_ip) ALL NODES KSAFE 1;

COMMENT ON TABLE netops_flow.network_flows IS
    'Raw NetFlow v5/v9, IPFIX, and sFlow records. 90-day retention. ~5-50M rows/day for 1000-device network.';
--rollback DROP TABLE IF EXISTS netops_flow.network_flows;

-- ------------------------------------------------------------
-- Changeset 003: flow_aggregates table
-- Pre-aggregated traffic summaries used for dashboards and
-- long-term trend analysis. Populated by Vertica scheduled
-- queries (every 5 minutes for hourly; nightly for daily).
--
-- Reduces query time on the Portal from seconds to milliseconds
-- for common dashboard widgets (Top-N, utilization trends).
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-10-003 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create flow_aggregates table — pre-aggregated traffic summaries (5min, 1hr, 1day buckets)
CREATE TABLE netops_flow.flow_aggregates (
    -- Time bucket
    agg_time            TIMESTAMP   NOT NULL ENCODING DELTAVAL
                            COMMENT 'Start of the aggregation bucket (truncated to interval)',
    agg_interval        VARCHAR(10) NOT NULL ENCODING RLE
                            COMMENT '5MIN, 1HOUR, 1DAY — aggregation granularity',

    -- Grouping dimensions
    exporter_ip         VARCHAR(45) NOT NULL ENCODING RLE,
    exporter_device_id  BIGINT               ENCODING RLE,
    interface_id        INTEGER              ENCODING RLE,
    src_prefix          VARCHAR(50)          ENCODING RLE,
    dst_prefix          VARCHAR(50)          ENCODING RLE,
    application_name    VARCHAR(100)         ENCODING RLE,
    protocol            SMALLINT             ENCODING RLE,
    src_as_number       INTEGER              ENCODING DELTA,
    dst_as_number       INTEGER              ENCODING DELTA,
    direction           CHAR(2)              ENCODING RLE
                            COMMENT 'IN=ingress, OT=egress',

    -- Aggregate metrics
    total_bytes         BIGINT      NOT NULL ENCODING DELTAVAL,
    total_packets       BIGINT      NOT NULL ENCODING DELTAVAL,
    flow_count          INTEGER     NOT NULL ENCODING DELTAVAL
                            COMMENT 'Number of raw flows contributing to this aggregate',
    unique_src_ips      INTEGER              ENCODING DELTAVAL,
    unique_dst_ips      INTEGER              ENCODING DELTAVAL,
    peak_bps            BIGINT               ENCODING DELTAVAL
                            COMMENT 'Peak bits-per-second observed in this bucket',
    avg_bps             FLOAT                ENCODING COMMONDELTA
                            COMMENT 'Average bits-per-second for this bucket',
    p95_bps             FLOAT                ENCODING COMMONDELTA
                            COMMENT '95th percentile bits-per-second',

    created_at          TIMESTAMP   NOT NULL DEFAULT NOW() ENCODING DELTAVAL
)
ORDER BY agg_interval, agg_time, exporter_ip, interface_id
SEGMENTED BY HASH(exporter_ip, interface_id, agg_interval) ALL NODES KSAFE 1;

COMMENT ON TABLE netops_flow.flow_aggregates IS
    'Pre-computed traffic aggregates (5min/1hr/1day) for DX NetOps dashboards. Replaces real-time OLAP queries.';
--rollback DROP TABLE IF EXISTS netops_flow.flow_aggregates;

-- ------------------------------------------------------------
-- Changeset 004: flow_policies table (dimension — UNSEGMENTED)
-- DX NetOps Flow policy definitions that control how flows
-- are classified, sampled, and stored.
-- This is a small lookup table — replicated to all nodes.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-10-004 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create flow_policies table — UNSEGMENTED dimension table for flow classification rules
CREATE TABLE netops_flow.flow_policies (
    policy_id           INTEGER     NOT NULL,
    policy_name         VARCHAR(255) NOT NULL,
    policy_type         VARCHAR(30) NOT NULL
                            COMMENT 'COLLECTION, RETENTION, SAMPLING, CLASSIFICATION, ALERT',
    is_enabled          BOOLEAN     NOT NULL DEFAULT TRUE,
    priority            SMALLINT    NOT NULL DEFAULT 100,
    match_criteria      LONG VARCHAR(65000)
                            COMMENT 'JSON: match conditions (source IPs, protocols, port ranges)',
    action_config       LONG VARCHAR(65000)
                            COMMENT 'JSON: action to take (store, drop, sample, classify)',
    retention_days      INTEGER
                            COMMENT 'Override retention for flows matching this policy',
    description         VARCHAR(1000),
    created_at          TIMESTAMP   NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMP   NOT NULL DEFAULT NOW()
)
ORDER BY priority, policy_id
UNSEGMENTED ALL NODES;  -- Small dimension table; replicate to all nodes for local joins

COMMENT ON TABLE netops_flow.flow_policies IS
    'Flow classification and retention policies — UNSEGMENTED dimension replicated to all Vertica nodes';
--rollback DROP TABLE IF EXISTS netops_flow.flow_policies;

-- ------------------------------------------------------------
-- Changeset 005: app_fingerprints table (dimension — UNSEGMENTED)
-- DPI application fingerprint definitions for flow
-- classification. Maps port + protocol combos to app names.
-- Updated nightly from the DX NetOps signature database.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-10-005 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create app_fingerprints dimension table — DPI application classification rules
CREATE TABLE netops_flow.app_fingerprints (
    app_id              INTEGER     NOT NULL,
    app_name            VARCHAR(100) NOT NULL,
    app_category        VARCHAR(50)
                            COMMENT 'BUSINESS, STREAMING, BACKUP, VOIP, SECURITY, GAMING, SOCIAL',
    protocols           VARCHAR(50)
                            COMMENT 'Comma-separated IP protocols: 6,17',
    port_ranges         VARCHAR(500)
                            COMMENT 'JSON port range definitions: [{"min":80,"max":80}]',
    is_encrypted        BOOLEAN     DEFAULT FALSE,
    risk_level          SMALLINT    DEFAULT 0
                            COMMENT '0=LOW, 1=MEDIUM, 2=HIGH, 3=CRITICAL (for security reporting)',
    signature_version   VARCHAR(20),
    updated_at          TIMESTAMP   NOT NULL DEFAULT NOW()
)
ORDER BY app_id
UNSEGMENTED ALL NODES;

-- Seed some OOTB application fingerprints
INSERT INTO netops_flow.app_fingerprints
    (app_id, app_name, app_category, protocols, port_ranges, is_encrypted, risk_level)
VALUES
    (1,  'HTTP',       'BUSINESS',   '6',    '[{"min":80,"max":80}]',        FALSE, 0),
    (2,  'HTTPS',      'BUSINESS',   '6',    '[{"min":443,"max":443}]',      TRUE,  0),
    (3,  'DNS',        'BUSINESS',   '17,6', '[{"min":53,"max":53}]',        FALSE, 1),
    (4,  'SSH',        'BUSINESS',   '6',    '[{"min":22,"max":22}]',        TRUE,  1),
    (5,  'SNMP',       'BUSINESS',   '17',   '[{"min":161,"max":162}]',      FALSE, 1),
    (6,  'NetFlow',    'BUSINESS',   '17',   '[{"min":2055,"max":2055}]',    FALSE, 0),
    (7,  'Syslog',     'BUSINESS',   '17',   '[{"min":514,"max":514}]',      FALSE, 0),
    (8,  'RDP',        'BUSINESS',   '6',    '[{"min":3389,"max":3389}]',    TRUE,  2),
    (9,  'SQL-Server', 'BUSINESS',   '6',    '[{"min":1433,"max":1433}]',    FALSE, 2),
    (10, 'MySQL',      'BUSINESS',   '6',    '[{"min":3306,"max":3306}]',    FALSE, 2),
    (11, 'Zoom',       'STREAMING',  '17,6', '[{"min":8801,"max":8802}]',    TRUE,  0),
    (12, 'BitTorrent', 'GAMING',     '6,17', '[{"min":6881,"max":6889}]',    FALSE, 3);
--rollback DROP TABLE IF EXISTS netops_flow.app_fingerprints;

-- ------------------------------------------------------------
-- Changeset 006: Query-optimized projection for Top-N analysis
-- Vertica projections are pre-sorted physical storage views.
-- This projection accelerates the most common Top-N queries
-- on the Portal dashboard: top talkers by bytes.
-- ------------------------------------------------------------
--changeset platform-dba:2024-04-10-006 dbms:vertica context:dev,staging,prod runInTransaction:false labels:release-24.2
--comment Create Vertica projection for Top-N flow analytics (src_ip + dst_ip byte sort)
CREATE PROJECTION netops_flow.network_flows_topn_proj (
    flow_start_time,
    src_ip,
    dst_ip,
    exporter_ip,
    application_name,
    protocol,
    bytes_in,
    bytes_out,
    packets_in,
    packets_out
)
AS
SELECT
    flow_start_time,
    src_ip,
    dst_ip,
    exporter_ip,
    application_name,
    protocol,
    bytes_in,
    bytes_out,
    packets_in,
    packets_out
FROM netops_flow.network_flows
ORDER BY flow_start_time DESC, bytes_in DESC, bytes_out DESC
SEGMENTED BY HASH(src_ip, dst_ip) ALL NODES KSAFE 1;
--rollback DROP PROJECTION IF EXISTS netops_flow.network_flows_topn_proj;
