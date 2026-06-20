# DX NetOps Database Architecture

## Overview

Broadcom DX NetOps uses a **multi-database, purpose-built architecture** where each database tier handles a specific function. This document describes the architecture, data flows, and integration points.

---

## High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│                     DX NetOps Platform                               │
│                                                                       │
│  ┌──────────────┐    ┌───────────────┐    ┌──────────────────────┐  │
│  │SpectroSERVER │    │  DX NetOps    │    │  NetOps Flow (NFA)   │  │
│  │  (Topology)  │    │    Portal     │    │   (Flow Collector)   │  │
│  └──────┬───────┘    └──────┬────────┘    └──────────┬───────────┘  │
│         │                   │                         │              │
│         ▼                   ▼                         ▼              │
│  ┌──────────────┐    ┌──────────────┐    ┌──────────────────────┐  │
│  │  SpectroSERV │    │ PostgreSQL   │    │      Vertica          │  │
│  │  ER Database │    │  (Portal)   │    │  (Flow Analytics +   │  │
│  │  (Proprietary│    │             │    │   Perf Metrics)       │  │
│  │   C++ model) │    │  - users    │    │                       │  │
│  │              │    │  - roles    │    │  - network_flows      │  │
│  │  - topology  │    │  - sso_cfg  │    │  - flow_aggregates    │  │
│  │  - inventory │    │  - oauth    │    │  - device_metrics     │  │
│  │  - live status│   │  - api_keys │    │  - interface_metrics  │  │
│  └──────────────┘    └──────────────┘    └──────────────────────┘  │
│                                                                       │
│  ┌──────────────────────────────────────────────────────────────┐   │
│  │                    MySQL (SRMDB)                              │   │
│  │                                                               │   │
│  │  srmdb schema:          event_manager schema:                │   │
│  │  - device               - event                              │   │
│  │  - interface            - event_policy                       │   │
│  │  - alarm                - event_action                       │   │
│  │  - alarm_history        - event_correlation                  │   │
│  │  - report_schedule                                           │   │
│  └──────────────────────────────────────────────────────────────┘   │
│                                                                       │
└─────────────────────────────────────────────────────────────────────┘
                              │
              ┌───────────────┼───────────────┐
              ▼               ▼               ▼
         ┌─────────┐    ┌──────────┐    ┌──────────┐
         │ Splunk  │    │ServiceNow│    │  Grafana  │
         │ (Logs)  │    │ (ITSM)   │    │(Dashboards│
         └─────────┘    └──────────┘    └──────────┘
```

---

## Data Flow

### Network Event Flow
```
Network Device
    │  (SNMP trap / syslog)
    ▼
SpectroSERVER
    │  Event detected, model updated
    ├──► SpectroSERVER DB (live topology update)
    ├──► MySQL SRMDB alarm table (alarm record created)
    ├──► MySQL event_manager (event policy evaluated)
    │         │  (if policy matches)
    │         ▼
    │    ServiceNow API (incident created)
    └──► Splunk (syslog forwarded)
```

### Network Flow (NFA) Pipeline
```
Network Device
    │  (NetFlow v9 / IPFIX / sFlow)
    ▼
NFA Collector
    │  (harvester service, MySQL config)
    ▼
NFA Aggregator
    │  (batch aggregation every 60s)
    ▼
Vertica (netops_flow schema)
    │  - Appended to network_flows table
    │  - Segmented by hash(src_ip) for MPP parallelism
    ▼
NFA Reporter (MySQL-backed report schedule)
    │
    ▼
DX NetOps Portal Dashboard
```

### Performance Metrics Pipeline
```
Polled Devices (SNMP, REST, CLI)
    │
    ▼
Performance Manager Collectors
    │  (multi-node collector cluster)
    ▼
Vertica (device_metrics, interface_metrics)
    │  - 5-minute raw metrics retained 90 days
    │  - 1-hour aggregates retained 2 years
    ▼
dbt (analytics transformation)
    │  - mart_network_performance
    │  - mart_event_analytics
    ▼
Grafana (Prometheus + Vertica datasource)
```

---

## Database Responsibilities Matrix

| Feature | MySQL (SRMDB) | MySQL (Event Mgr) | PostgreSQL | Vertica |
|---|---|---|---|---|
| Device inventory | ✓ | | | |
| Interface inventory | ✓ | | | |
| Alarm management | ✓ | | | |
| Event policies | | ✓ | | |
| User management | | | ✓ | |
| OAuth/SSO config | | | ✓ | |
| API keys | | | ✓ | |
| Flow records | | | | ✓ |
| Performance metrics | | | | ✓ |
| Analytics models | | | ✓ | ✓ |
| Report scheduling | ✓ | | | |

---

## Integration Points

### Kafka Integration
In high-scale deployments, events and flow data are buffered through Kafka:
```
SpectroSERVER → Kafka topic: netops.events → MySQL SRMDB consumer
NFA Collector  → Kafka topic: netops.flows  → Vertica COPY consumer
```

### Splunk Integration
```
MySQL slow query log → Splunk HEC → DB performance dashboard
MySQL error log      → Splunk HEC → Alert on critical errors
Ansible playbook logs → Splunk HEC → Audit trail
```

### ServiceNow Integration
DX NetOps Portal connects to ServiceNow via REST API:
- MySQL `event_action` table stores ServiceNow webhook URL + credentials
- On event policy match → POST to ServiceNow /api/now/table/incident

---

## Data Retention Policies

| Data Type | Hot (Vertica) | Warm (S3) | Delete |
|---|---|---|---|
| Raw flows (5-min) | 90 days | 1 year | 2 years |
| Flow aggregates (1-hr) | 2 years | 5 years | 7 years |
| Device metrics (5-min) | 90 days | 1 year | 2 years |
| Metric aggregates (1-hr) | 2 years | 5 years | 7 years |
| Alarms | Indefinite | N/A | Manual |
| Audit logs | 1 year | 6 years | 7 years |

---

## Sizing Guidelines

### MySQL SRMDB
- **Small** (<1,000 devices): 4 vCPU, 16 GB RAM, 100 GB SSD
- **Medium** (1,000–10,000 devices): 8 vCPU, 32 GB RAM, 500 GB SSD
- **Large** (>10,000 devices): 16 vCPU, 64 GB RAM, 2 TB SSD, Multi-AZ

### Vertica
- **Rule of thumb**: 1 TB raw data per Vertica node (3-5x compression expected)
- **DX NetOps Flow**: Estimate 1 GB/day per 1,000 monitored flows
- **Minimum production**: 3 nodes (K-safety 1), 500 GB EBS each
- **Recommended production**: 5 nodes (K-safety 2), 2 TB each

### PostgreSQL Portal
- Generally lightweight; 4 vCPU, 16 GB RAM handles most deployments
- Main concern: concurrent portal user sessions (max_connections=200 default)
