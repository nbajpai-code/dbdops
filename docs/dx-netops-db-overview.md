# DX NetOps Database Deep-Dive

## MySQL — SRMDB (Service Reporting/Management Database)

### Purpose
The SRMDB is the **operational heartbeat database** of DX NetOps. It stores real-time device inventory, active alarms, and report scheduling. The Report Manager Service queries it directly to produce NOC dashboards and executive reports.

### Key Tables

```sql
-- Core device inventory (synced from SpectroSERVER via REST API)
device
├── id              BIGINT UNSIGNED PK
├── hostname        VARCHAR(255)
├── ip_address      VARCHAR(45)          -- Supports IPv6
├── model_handle    VARCHAR(50)          -- SpectroSERVER model handle
├── device_type     VARCHAR(100)         -- Router, Switch, Firewall, etc.
├── vendor          VARCHAR(100)
├── os_version      VARCHAR(255)
├── community_string VARCHAR(100) NULL   -- SNMPv2 (encrypted at rest)
├── snmp_version    TINYINT DEFAULT 2    -- 1, 2, 3
├── polling_interval INT DEFAULT 300     -- seconds
├── last_seen       DATETIME(3)
├── status          ENUM('up','down','maintenance','unknown')
└── created_at      DATETIME(3)

-- Network interface inventory
interface
├── id              BIGINT UNSIGNED PK
├── device_id       BIGINT UNSIGNED FK → device.id
├── if_index        INT               -- SNMP ifIndex
├── if_name         VARCHAR(100)
├── if_alias        VARCHAR(255)
├── if_speed        BIGINT            -- bps
├── if_type         VARCHAR(50)       -- ethernetCsmacd, softwareLoopback, etc.
└── admin_status    ENUM('up','down','testing')

-- Active alarms
alarm
├── id              BIGINT UNSIGNED PK
├── device_id       BIGINT UNSIGNED FK
├── interface_id    BIGINT UNSIGNED FK NULL
├── alarm_type      VARCHAR(100)      -- InterfaceDown, CpuThreshold, etc.
├── severity        TINYINT           -- 1=Critical, 2=Major, 3=Minor, 4=Warning, 5=Info
├── message         TEXT
├── acknowledged    TINYINT(1) DEFAULT 0
├── acknowledged_by VARCHAR(255) NULL
├── acknowledged_at DATETIME(3) NULL
├── created_at      DATETIME(3) NOT NULL
└── updated_at      DATETIME(3) NOT NULL

-- Alarm history (cleared alarms moved here for audit)
alarm_history
├── id              BIGINT UNSIGNED PK
├── alarm_id        BIGINT UNSIGNED   -- Original alarm.id
├── device_id       BIGINT UNSIGNED
├── alarm_type      VARCHAR(100)
├── severity        TINYINT
├── duration_seconds INT              -- How long the alarm lasted
├── cleared_at      DATETIME(3)
└── created_at      DATETIME(3)      -- When original alarm was raised

-- Report scheduling
report_schedule
├── id              BIGINT UNSIGNED PK
├── report_name     VARCHAR(255)
├── report_type     ENUM('pdf','csv','html')
├── schedule_cron   VARCHAR(100)      -- Quartz cron expression
├── recipients      TEXT              -- JSON array of email addresses
├── last_run_at     DATETIME(3) NULL
└── created_by      VARCHAR(255)
```

### Query Patterns
- High-frequency reads: `SELECT * FROM alarm WHERE acknowledged=0 ORDER BY severity ASC` (NOC dashboard, runs every 30s)
- Batch writes: bulk alarm insert from SpectroSERVER event forwarding
- Analytics: `JOIN alarm_history ah ON ah.device_id = d.id GROUP BY d.hostname` (MTTR reports)

---

## MySQL — Event Manager Schema

### Purpose
Stores **event correlation rules and actions**. When an alarm enters the SRMDB, the Event Manager evaluates policies to decide whether to create a ticket in ServiceNow, send an email, suppress the alarm, or correlate it with related events.

### Key Tables

```sql
event_policy
├── id              BIGINT UNSIGNED PK
├── policy_name     VARCHAR(255)
├── match_condition TEXT              -- JSON: {"severity": {"gte": 2}, "device_type": "Router"}
├── enabled         TINYINT(1) DEFAULT 1
└── priority        INT DEFAULT 100   -- Lower = higher priority

event_action
├── id              BIGINT UNSIGNED PK
├── policy_id       BIGINT UNSIGNED FK → event_policy.id
├── action_type     ENUM('servicenow','email','webhook','suppress','escalate')
├── action_config   JSON              -- Action-specific config
└── order_num       INT DEFAULT 1     -- Execution order within policy

event_correlation
├── id              BIGINT UNSIGNED PK
├── parent_alarm_id BIGINT UNSIGNED
├── child_alarm_id  BIGINT UNSIGNED
├── correlation_type VARCHAR(50)      -- 'root_cause', 'symptom', 'related'
└── created_at      DATETIME(3)
```

---

## PostgreSQL — Portal Database

### Purpose
Manages **user authentication, authorization, and API security** for the DX NetOps Portal. Added as a separate database in DX NetOps 21.x to support cloud-native deployment patterns.

### Key Tables

```sql
users
├── id              UUID PK DEFAULT gen_random_uuid()
├── username        VARCHAR(255) UNIQUE NOT NULL
├── email           VARCHAR(255) UNIQUE NOT NULL
├── password_hash   VARCHAR(255) NULL   -- NULL for SSO-only users
├── full_name       VARCHAR(255)
├── department      VARCHAR(255)
├── is_active       BOOLEAN DEFAULT TRUE
├── last_login_at   TIMESTAMPTZ
└── created_at      TIMESTAMPTZ DEFAULT NOW()

roles
├── id              SERIAL PK
├── role_name       VARCHAR(100) UNIQUE NOT NULL  -- 'admin', 'operator', 'viewer'
├── description     TEXT
└── permissions     JSONB              -- {"alarms": ["read","ack"], "reports": ["read","create"]}

oauth_clients
├── id              UUID PK
├── client_name     VARCHAR(255)
├── client_id       VARCHAR(100) UNIQUE
├── client_secret   VARCHAR(255)       -- Hashed (bcrypt)
├── redirect_uris   JSONB
├── grant_types     TEXT[]             -- ARRAY: ['authorization_code', 'refresh_token']
├── scopes          TEXT[]
└── created_at      TIMESTAMPTZ

sso_config
├── id              SERIAL PK
├── provider_type   VARCHAR(50)        -- 'saml', 'oidc', 'ldap'
├── provider_name   VARCHAR(255)       -- 'Okta', 'Azure AD', 'Active Directory'
├── config          JSONB              -- Provider-specific settings
├── is_enabled      BOOLEAN DEFAULT FALSE
└── updated_at      TIMESTAMPTZ
```

---

## Vertica — Flow Analytics & Performance Metrics

### Purpose
Vertica handles **massive-scale time-series data** — network flows and device metrics. Its columnar MPP architecture allows querying billions of rows in seconds.

### netops_flow Schema

```sql
-- Raw flow records (high ingest rate: 10k-1M flows/minute in large deployments)
network_flows
├── flow_id         INT NOT NULL          -- SEQUENCE
├── flow_time       TIMESTAMPTZ NOT NULL  -- Start time of flow
├── src_ip          VARCHAR(45)
├── dst_ip          VARCHAR(45)
├── src_port        INT
├── dst_port        INT
├── protocol        TINYINT               -- 6=TCP, 17=UDP, 1=ICMP
├── bytes           BIGINT
├── packets         BIGINT
├── device_id       BIGINT                -- FK to SRMDB device (logical)
└── if_index        INT
-- SEGMENTED BY HASH(src_ip) ALL NODES;  -- MPP distribution key
-- KSAFE 1;                               -- Fault tolerance

-- Pre-aggregated flows (materialized hourly by dbt or Vertica scheduled jobs)
flow_aggregates
├── agg_id          INT NOT NULL
├── agg_hour        TIMESTAMPTZ NOT NULL  -- Truncated to hour
├── src_ip          VARCHAR(45)
├── dst_ip          VARCHAR(45)
├── protocol        TINYINT
├── total_bytes     BIGINT
├── total_packets   BIGINT
├── flow_count      INT
└── device_id       BIGINT
-- SEGMENTED BY HASH(device_id, agg_hour) ALL NODES;
```

### Performance Metrics Schema

```sql
device_metrics
├── metric_id       INT NOT NULL
├── device_id       BIGINT NOT NULL
├── metric_time     TIMESTAMPTZ NOT NULL
├── cpu_utilization NUMERIC(5,2)          -- Percentage
├── memory_utilization NUMERIC(5,2)
├── temperature     NUMERIC(5,1) NULL     -- Celsius, if available
└── uptime_seconds  BIGINT

interface_metrics
├── metric_id       INT NOT NULL
├── device_id       BIGINT NOT NULL
├── if_index        INT NOT NULL
├── metric_time     TIMESTAMPTZ NOT NULL
├── in_octets       BIGINT
├── out_octets      BIGINT
├── in_errors       INT
├── out_errors      INT
├── in_discards     INT
└── out_discards    INT
-- Both tables: SEGMENTED BY HASH(device_id) ALL NODES KSAFE 1;
```

### Vertica Projection Design
Vertica automatically creates projections, but for DX NetOps workloads, custom projections significantly improve query performance:

```sql
-- Optimized projection for "top talkers" reports
CREATE PROJECTION network_flows_by_src
    AS SELECT flow_time, src_ip, dst_ip, protocol, bytes, packets, device_id
    FROM network_flows
    ORDER BY src_ip, flow_time
    SEGMENTED BY HASH(src_ip) ALL NODES KSAFE 1;
```
