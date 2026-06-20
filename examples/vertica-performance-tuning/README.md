# Vertica Performance Tuning Guide — DX NetOps Flow Analytics

## Overview

Vertica's columnar MPP (Massively Parallel Processing) architecture requires different optimization strategies than row-oriented databases. This guide covers performance tuning specifically for DX NetOps flow analytics and performance metrics workloads.

---

## Understanding Vertica's Architecture

```
Vertica 3-Node Cluster (K-safety 1)
┌─────────────┐  ┌─────────────┐  ┌─────────────┐
│   Node 01   │  │   Node 02   │  │   Node 03   │
│  (Initiator)│  │             │  │             │
│             │  │             │  │             │
│ network_flows│ │ network_flows│ │ network_flows│
│ 1/3 of data │  │ 1/3 of data │  │ 1/3 of data │
│  +           │  │ +            │  │ +            │
│ buddy copy  │  │ buddy copy  │  │ buddy copy  │
└─────────────┘  └─────────────┘  └─────────────┘
         ▲              ▲              ▲
         └──────────────┴──────────────┘
                  Query fan-out
              (all nodes execute in parallel)
```

Key concepts:
- **Projections**: Physical sort/segment definitions of data (like materialized views)
- **Segmentation**: How data is distributed across nodes (choose carefully!)
- **K-safety**: Number of node failures the cluster can survive (K=1 means survive 1 failure)
- **Epochs**: Vertica's MVCC-like versioning; old epochs need periodic purging (`DO_TM_TASK('mergeout')`)

---

## Segmentation Strategy for DX NetOps

### network_flows Table

```sql
-- BAD: Segmented by auto-increment ID (uneven distribution)
CREATE TABLE network_flows_bad (
    flow_id     INT NOT NULL,
    ...
)
SEGMENTED BY HASH(flow_id) ALL NODES KSAFE 1;

-- GOOD: Segmented by src_ip (even distribution, good for top-talkers queries)
CREATE TABLE network_flows (
    flow_id     INT NOT NULL,
    flow_time   TIMESTAMPTZ NOT NULL,
    src_ip      VARCHAR(45),
    dst_ip      VARCHAR(45),
    protocol    TINYINT,
    bytes       BIGINT,
    device_id   BIGINT
)
ORDER BY flow_time, src_ip
SEGMENTED BY HASH(src_ip) ALL NODES KSAFE 1;
```

**Why `src_ip`?** Most DX NetOps flow queries filter or group by source IP (top talkers, bandwidth by source). Segmenting by `src_ip` means each node processes its own segment of IPs independently — no inter-node shuffle needed.

### device_metrics Table

```sql
-- Segmented by device_id (device-specific queries are fully local)
CREATE TABLE device_metrics (
    metric_id       INT NOT NULL,
    device_id       BIGINT NOT NULL,
    metric_time     TIMESTAMPTZ NOT NULL,
    cpu_utilization NUMERIC(5,2),
    memory_utilization NUMERIC(5,2)
)
ORDER BY device_id, metric_time
SEGMENTED BY HASH(device_id) ALL NODES KSAFE 1;
```

---

## Projection Design

### Default vs. Custom Projections

Vertica auto-creates one projection per table. For DX NetOps, add custom projections for common query patterns:

```sql
-- Projection 1: Top talkers (src_ip-based queries)
CREATE PROJECTION network_flows_by_src_ip
    AS SELECT flow_time, src_ip, dst_ip, bytes, packets, device_id
    FROM network_flows
    ORDER BY src_ip, flow_time
    SEGMENTED BY HASH(src_ip) ALL NODES KSAFE 1;

-- Projection 2: Flow timeline (time-range queries for dashboards)
CREATE PROJECTION network_flows_by_time
    AS SELECT flow_time, src_ip, dst_ip, protocol, bytes, device_id
    FROM network_flows
    ORDER BY flow_time, device_id
    UNSEGMENTED ALL NODES;   -- Replicated: small overhead, fast for time queries

-- Projection 3: Protocol breakdown (protocol distribution reports)
CREATE PROJECTION network_flows_by_protocol
    AS SELECT protocol, flow_time, bytes, packets
    FROM network_flows
    ORDER BY protocol, flow_time
    SEGMENTED BY HASH(protocol) ALL NODES KSAFE 1;

-- Refresh projections (make them active)
SELECT MAKE_AHM_NOW();
SELECT DO_TM_TASK('mergeout');
```

---

## Compression Tuning

Vertica supports column-level encoding. For DX NetOps:

```sql
-- Highly repetitive values → RLE (Run-Length Encoding)
-- protocol is often repeated (mostly TCP=6, UDP=17)
CREATE TABLE network_flows_compressed (
    flow_id     INT          ENCODING DELTAVAL,
    flow_time   TIMESTAMPTZ  ENCODING DELTA,      -- Good for sequential timestamps
    src_ip      VARCHAR(45)  ENCODING RLE,         -- Many repeat IPs
    dst_ip      VARCHAR(45)  ENCODING RLE,
    protocol    TINYINT      ENCODING RLE,         -- Very repetitive!
    bytes       BIGINT       ENCODING DELTAVAL,    -- Deltas compress well
    packets     INT          ENCODING DELTAVAL,
    device_id   BIGINT       ENCODING RLE          -- Limited unique devices
)
ORDER BY protocol, src_ip, flow_time;              -- ORDER matters for RLE!
```

**Encoding reference:**
| Encoding | Best For |
|---|---|
| `RLE` | Low-cardinality, sorted columns (protocol, device_id) |
| `DELTA` / `DELTAVAL` | Monotonically increasing values (timestamps, IDs) |
| `ZSTD` | High-cardinality strings (free-form text) |
| `AUTO` | Let Vertica decide (safe default) |

---

## Query Optimization

### Use EXPLAIN to Understand Plans

```sql
EXPLAIN
SELECT src_ip, SUM(bytes) AS total_bytes
FROM network_flows
WHERE flow_time BETWEEN '2024-01-01' AND '2024-01-02'
GROUP BY src_ip
ORDER BY total_bytes DESC
LIMIT 20;
-- Look for: "Projection: network_flows_by_src_ip" (not the super-projection)
-- Red flags: "RESEGMENT" (inter-node shuffle), "SORT" on large datasets
```

### Avoid SELECT *

```sql
-- BAD: Columnar DBs hurt from wide selects
SELECT * FROM network_flows WHERE flow_time > NOW() - INTERVAL '1 hour';

-- GOOD: Select only needed columns
SELECT flow_time, src_ip, bytes FROM network_flows
WHERE flow_time > NOW() - INTERVAL '1 hour';
```

### Time-Based Partitioning (Data Lifecycle)

```sql
-- Partition by month for automatic data lifecycle management
CREATE TABLE network_flows_partitioned (
    flow_id     INT NOT NULL,
    flow_time   TIMESTAMPTZ NOT NULL,
    src_ip      VARCHAR(45),
    bytes       BIGINT
)
PARTITION BY (YEAR(flow_time) * 100 + MONTH(flow_time))
-- e.g., partition 202401 = January 2024

-- Remove old data efficiently (no row-by-row delete)
SELECT DROP_PARTITIONS('network_flows_partitioned', '202301', '202306');
-- Drops partitions Jan 2023 through Jun 2023 instantly
```

---

## Maintenance Commands

```bash
# Check cluster health
vsql -c "SELECT node_name, node_state, is_primary FROM nodes;"

# Check K-safety
vsql -c "SELECT current_fault_tolerance FROM fault_tolerance_status;"

# Find slow queries (>10 seconds)
vsql -c "SELECT request_id, node_name, query_duration_us/1000000 AS seconds, query
         FROM query_profiles
         WHERE query_duration_us > 10000000
         ORDER BY query_duration_us DESC LIMIT 10;"

# Run Database Designer (auto-suggest projections)
vsql -c "SELECT DESIGNER_RUN_POPULATOR();"

# Trigger mergeout (merge ROS containers → improve read performance)
vsql -c "SELECT DO_TM_TASK('mergeout', 'network_flows');"

# Check disk space per node
vsql -c "SELECT node_name, storage_path,
                storage_usage/1073741824.0 AS used_gb,
                disk_space_free_gb
         FROM disk_storage;"
```

---

## DX NetOps Specific Tuning

### NFA Ingestion Tuning

For high-volume flow ingestion, use COPY with direct load:

```sql
-- Fast bulk load (bypasses WOS buffer, goes directly to ROS)
COPY network_flows (flow_time, src_ip, dst_ip, protocol, bytes, packets, device_id)
FROM 'flows_20240115.csv' DELIMITER ',' DIRECT;

-- Monitor ingestion rate
SELECT event_type, SUM(rows_loaded) AS total_rows, MAX(time) AS last_load
FROM load_streams
WHERE time > NOW() - INTERVAL '1 hour'
GROUP BY event_type;
```

### Resource Pool Configuration

```sql
-- Create dedicated resource pool for DX NetOps dashboards (high priority)
CREATE RESOURCE POOL netops_dashboard
    MEMORYSIZE '20%'
    MAXMEMORYSIZE '30%'
    PRIORITY 10
    MAXCONCURRENCY 20;

-- Assign portal service user to pool
ALTER USER portal_reader RESOURCE POOL netops_dashboard;

-- Create pool for batch ETL (lower priority)
CREATE RESOURCE POOL netops_etl
    MEMORYSIZE '10%'
    MAXMEMORYSIZE '20%'
    PRIORITY -10
    MAXCONCURRENCY 5;
```
