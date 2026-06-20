-- liquibase formatted sql
-- ============================================================
-- DX NetOps Event Manager Schema — MySQL 8.0
-- ============================================================
-- The Event Manager (EM) is the rule-based event processing
-- engine in DX NetOps. It receives raw SNMP traps, syslog
-- messages, and internal SpectroSERVER events, then applies
-- policies to correlate, suppress, enrich, and escalate them.
--
-- Key components modelled here:
--   event          - Raw or processed event record
--   event_policy   - Rule definitions for event processing
--   event_action   - Actions triggered by policy matches
--   event_correlation - Parent-child alarm correlation groups
--
-- All timestamps are stored in UTC. The EM engine handles
-- timezone conversion before presenting to the Portal.
-- ============================================================

-- ------------------------------------------------------------
-- Changeset 001: event table
-- Raw events ingested from all sources. Events can be:
--   TRAP      - SNMP trap from a managed device
--   SYSLOG    - Syslog message (via syslog collector)
--   SPECTRUM  - Internal SpectroSERVER event
--   REST      - Externally injected via REST API
--   SYNTHETIC - Synthetic test failure (e.g. ping, HTTP)
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-15-001 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create event table — raw event ingestion from all DX NetOps sources
CREATE TABLE `event` (
    `event_id`          BIGINT UNSIGNED     NOT NULL AUTO_INCREMENT    COMMENT 'Surrogate primary key',
    `event_uuid`        CHAR(36)            NOT NULL                   COMMENT 'Globally unique event UUID (RFC 4122)',
    `source_type`       VARCHAR(20)         NOT NULL                   COMMENT 'TRAP, SYSLOG, SPECTRUM, REST, SYNTHETIC',
    `source_ip`         VARCHAR(45)         NOT NULL                   COMMENT 'IP address of the originating device/host',
    `source_port`       SMALLINT UNSIGNED   NULL                       COMMENT 'UDP/TCP source port (SNMP=162, Syslog=514)',
    `device_id`         BIGINT UNSIGNED     NULL                       COMMENT 'FK → srmdb.device.device_id (NULL if unknown)',
    `raw_payload`       MEDIUMTEXT          NULL                       COMMENT 'Raw event payload (hex-encoded SNMP PDU or syslog text)',
    `event_type_oid`    VARCHAR(255)        NULL                       COMMENT 'SNMP trap OID or Spectrum event type (hex)',
    `event_severity`    TINYINT UNSIGNED    NOT NULL DEFAULT 0         COMMENT '0=CLEAR, 1=INFO, 2=WARN, 3=MINOR, 4=MAJOR, 5=CRITICAL',
    `event_category`    VARCHAR(50)         NULL                       COMMENT 'FAULT, THRESHOLD, CONFIG, SECURITY, PERFORMANCE',
    `event_title`       VARCHAR(512)        NOT NULL                   COMMENT 'Processed event title after enrichment',
    `event_message`     MEDIUMTEXT          NULL                       COMMENT 'Full processed event message',
    `varbinds`          JSON                NULL                       COMMENT 'SNMP varbinds as JSON object: {"1.3.6.1...": "value"}',
    `enrichment`        JSON                NULL                       COMMENT 'Enrichment data added by Event Manager policies',
    `policy_matched`    VARCHAR(255)        NULL                       COMMENT 'Name of the event_policy that matched this event',
    `is_correlated`     TINYINT(1)          NOT NULL DEFAULT 0         COMMENT '1=absorbed into a correlation group',
    `correlation_id`    BIGINT UNSIGNED     NULL                       COMMENT 'FK → event_correlation.correlation_id',
    `is_suppressed`     TINYINT(1)          NOT NULL DEFAULT 0         COMMENT '1=suppressed by maintenance window or policy',
    `is_alarm_created`  TINYINT(1)          NOT NULL DEFAULT 0         COMMENT '1=this event resulted in alarm creation',
    `alarm_id`          BIGINT UNSIGNED     NULL                       COMMENT 'FK → srmdb.alarm.alarm_id (if alarm was created)',
    `received_at`       DATETIME(3)         NOT NULL DEFAULT CURRENT_TIMESTAMP(3) COMMENT 'Sub-millisecond receive timestamp',
    `processed_at`      DATETIME(3)         NULL                       COMMENT 'Timestamp when EM finished processing',
    `process_duration_ms` INT UNSIGNED      NULL                       COMMENT 'Processing time in milliseconds',

    PRIMARY KEY (`event_id`),
    UNIQUE KEY `uq_event_uuid` (`event_uuid`),
    KEY `idx_event_source_ip` (`source_ip`),
    KEY `idx_event_device` (`device_id`),
    KEY `idx_event_severity` (`event_severity`),
    KEY `idx_event_source_type` (`source_type`),
    KEY `idx_event_received_at` (`received_at`),
    KEY `idx_event_correlated` (`is_correlated`, `correlation_id`),
    KEY `idx_event_policy` (`policy_matched`),
    KEY `idx_event_category` (`event_category`)

) ENGINE=InnoDB
  DEFAULT CHARSET=utf8mb4
  COLLATE=utf8mb4_unicode_ci
  COMMENT='Raw and processed events from all DX NetOps sources'
  PARTITION BY RANGE (TO_DAYS(received_at)) (
    PARTITION p_2024_q1 VALUES LESS THAN (TO_DAYS('2024-04-01')),
    PARTITION p_2024_q2 VALUES LESS THAN (TO_DAYS('2024-07-01')),
    PARTITION p_2024_q3 VALUES LESS THAN (TO_DAYS('2024-10-01')),
    PARTITION p_2024_q4 VALUES LESS THAN (TO_DAYS('2025-01-01')),
    PARTITION p_future   VALUES LESS THAN MAXVALUE
  );
--rollback DROP TABLE IF EXISTS `event`;

-- ------------------------------------------------------------
-- Changeset 002: event_policy table
-- Event processing rules evaluated by the Event Manager
-- against each incoming event. Policies are evaluated in
-- priority order (lower number = higher priority).
-- Policy types:
--   ENRICHMENT    - Add metadata (site, owner, tier)
--   SUPPRESSION   - Drop matching events entirely
--   CORRELATION   - Group related events into one alarm
--   ESCALATION    - Route to specific teams / tools
--   TRANSFORMATION - Rewrite event fields
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-15-002 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create event_policy table — Event Manager processing rules
CREATE TABLE `event_policy` (
    `policy_id`         BIGINT UNSIGNED     NOT NULL AUTO_INCREMENT,
    `policy_name`       VARCHAR(255)        NOT NULL                   COMMENT 'Unique human-readable policy name',
    `policy_type`       VARCHAR(30)         NOT NULL                   COMMENT 'ENRICHMENT, SUPPRESSION, CORRELATION, ESCALATION, TRANSFORMATION',
    `priority`          SMALLINT UNSIGNED   NOT NULL DEFAULT 100       COMMENT 'Evaluation order: lower = higher priority',
    `is_enabled`        TINYINT(1)          NOT NULL DEFAULT 1         COMMENT '1=active, 0=disabled',
    `description`       TEXT                NULL                       COMMENT 'Policy purpose and author notes',

    -- Match criteria (all ANDed unless otherwise noted)
    `match_source_types`    JSON            NULL COMMENT 'Array of source types to match: ["TRAP","SYSLOG"]',
    `match_source_ips`      JSON            NULL COMMENT 'Array of IP CIDRs: ["10.0.0.0/8"]',
    `match_event_oids`      JSON            NULL COMMENT 'Array of OID prefixes to match',
    `match_severity_min`    TINYINT UNSIGNED NULL COMMENT 'Minimum severity to match',
    `match_severity_max`    TINYINT UNSIGNED NULL COMMENT 'Maximum severity to match',
    `match_device_types`    JSON            NULL COMMENT 'Device types to match: ["ROUTER","FIREWALL"]',
    `match_site_codes`      JSON            NULL COMMENT 'Site codes to match: ["DC-NYC-01"]',
    `match_regex_pattern`   VARCHAR(1000)   NULL COMMENT 'PCRE regex applied to event_title + event_message',

    -- Action configuration
    `action_config`         JSON            NOT NULL                   COMMENT 'Policy-type-specific action config as JSON',

    -- Maintenance windows
    `maintenance_window`    JSON            NULL                       COMMENT 'Optional cron-based maintenance window where policy is active',

    -- Audit
    `created_by`        VARCHAR(100)        NOT NULL DEFAULT 'admin',
    `created_at`        DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP,
    `updated_by`        VARCHAR(100)        NULL,
    `updated_at`        DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    `version`           INT UNSIGNED        NOT NULL DEFAULT 1         COMMENT 'Optimistic locking version counter',

    PRIMARY KEY (`policy_id`),
    UNIQUE KEY `uq_policy_name` (`policy_name`),
    KEY `idx_policy_type` (`policy_type`),
    KEY `idx_policy_priority` (`priority`),
    KEY `idx_policy_enabled` (`is_enabled`)

) ENGINE=InnoDB
  DEFAULT CHARSET=utf8mb4
  COLLATE=utf8mb4_unicode_ci
  COMMENT='Event Manager policy rules — evaluated in priority order against all incoming events';
--rollback DROP TABLE IF EXISTS `event_policy`;

-- ------------------------------------------------------------
-- Changeset 003: event_action table
-- Log of actions taken by the Event Manager as a result of
-- policy matches. Provides an audit trail for every automated
-- response (ticket creation, email, webhook, suppression).
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-15-003 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create event_action table — audit log of EM automated actions
CREATE TABLE `event_action` (
    `action_id`         BIGINT UNSIGNED     NOT NULL AUTO_INCREMENT,
    `event_id`          BIGINT UNSIGNED     NOT NULL                   COMMENT 'FK → event.event_id',
    `policy_id`         BIGINT UNSIGNED     NOT NULL                   COMMENT 'FK → event_policy.policy_id',
    `action_type`       VARCHAR(50)         NOT NULL                   COMMENT 'CREATE_TICKET, SEND_EMAIL, WEBHOOK, SUPPRESS, CORRELATE, ENRICH, PagerDuty',
    `action_status`     VARCHAR(20)         NOT NULL DEFAULT 'PENDING' COMMENT 'PENDING, SUCCESS, FAILED, SKIPPED',
    `action_target`     VARCHAR(500)        NULL                       COMMENT 'Destination: email addr, webhook URL, ticket system URL',
    `action_payload`    JSON                NULL                       COMMENT 'Full payload sent to the action target',
    `action_response`   TEXT                NULL                       COMMENT 'Response body from the action target',
    `http_status_code`  SMALLINT UNSIGNED   NULL                       COMMENT 'HTTP response code (for webhook/REST actions)',
    `ticket_id`         VARCHAR(100)        NULL                       COMMENT 'External ticket ID (ServiceNow INC, Jira ticket)',
    `retry_count`       TINYINT UNSIGNED    NOT NULL DEFAULT 0         COMMENT 'Number of retry attempts',
    `error_message`     TEXT                NULL                       COMMENT 'Error details if action_status = FAILED',
    `executed_at`       DATETIME(3)         NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    `completed_at`      DATETIME(3)         NULL,
    `duration_ms`       INT UNSIGNED        NULL,

    PRIMARY KEY (`action_id`),
    KEY `idx_ea_event` (`event_id`),
    KEY `idx_ea_policy` (`policy_id`),
    KEY `idx_ea_status` (`action_status`),
    KEY `idx_ea_type` (`action_type`),
    KEY `idx_ea_executed_at` (`executed_at`),
    KEY `idx_ea_ticket` (`ticket_id`),

    CONSTRAINT `fk_ea_event`
        FOREIGN KEY (`event_id`)
        REFERENCES `event` (`event_id`)
        ON DELETE CASCADE,

    CONSTRAINT `fk_ea_policy`
        FOREIGN KEY (`policy_id`)
        REFERENCES `event_policy` (`policy_id`)
        ON DELETE RESTRICT

) ENGINE=InnoDB
  DEFAULT CHARSET=utf8mb4
  COLLATE=utf8mb4_unicode_ci
  COMMENT='Audit log of all automated actions taken by the Event Manager';
--rollback DROP TABLE IF EXISTS `event_action`;

-- ------------------------------------------------------------
-- Changeset 004: event_correlation table
-- Groups related events into a single correlation unit.
-- Correlation is key in DX NetOps for root cause analysis —
-- a single switch failure may generate hundreds of downstream
-- events. Correlation collapses these into one alarm.
--
-- parent_event_id:  The root cause event (e.g. link down)
-- child_events are tracked in event.correlation_id FK
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-15-004 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create event_correlation table — root cause correlation groups
CREATE TABLE `event_correlation` (
    `correlation_id`    BIGINT UNSIGNED     NOT NULL AUTO_INCREMENT,
    `correlation_key`   VARCHAR(255)        NOT NULL                   COMMENT 'Computed correlation key (device+type+window)',
    `correlation_name`  VARCHAR(255)        NULL                       COMMENT 'Human-readable name (e.g. DC-NYC-01 Core Switch Failure)',
    `root_cause_event_id` BIGINT UNSIGNED   NULL                       COMMENT 'FK → event.event_id (identified root cause)',
    `policy_id`         BIGINT UNSIGNED     NULL                       COMMENT 'FK → event_policy.policy_id (correlation rule that created this)',
    `correlated_count`  INT UNSIGNED        NOT NULL DEFAULT 1         COMMENT 'Number of events absorbed into this correlation',
    `status`            VARCHAR(20)         NOT NULL DEFAULT 'OPEN'    COMMENT 'OPEN, CLEARED, EXPIRED',
    `severity`          TINYINT UNSIGNED    NOT NULL DEFAULT 0         COMMENT 'Highest severity seen in this correlation group',
    `alarm_id`          BIGINT UNSIGNED     NULL                       COMMENT 'FK → alarm.alarm_id (the single alarm created)',
    `correlation_window_sec` INT UNSIGNED   NOT NULL DEFAULT 300       COMMENT 'Time window in seconds for grouping events',
    `first_event_at`    DATETIME(3)         NOT NULL,
    `last_event_at`     DATETIME(3)         NOT NULL,
    `cleared_at`        DATETIME(3)         NULL,
    `created_at`        DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP,

    PRIMARY KEY (`correlation_id`),
    UNIQUE KEY `uq_correlation_key` (`correlation_key`, `status`),
    KEY `idx_ec_status` (`status`),
    KEY `idx_ec_severity` (`severity`),
    KEY `idx_ec_first_event` (`first_event_at`),
    KEY `idx_ec_alarm` (`alarm_id`)

) ENGINE=InnoDB
  DEFAULT CHARSET=utf8mb4
  COLLATE=utf8mb4_unicode_ci
  COMMENT='Event correlation groups — collapses related events to a single alarm for RCA';
--rollback DROP TABLE IF EXISTS `event_correlation`;

-- ------------------------------------------------------------
-- Changeset 005: Seed default event policies (dev/staging)
-- Default policies ship with DX NetOps out of the box.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-15-005 dbms:mysql context:dev,staging labels:release-24.2
--comment Seed default OOTB event policies for DX NetOps
INSERT INTO `event_policy`
    (`policy_name`, `policy_type`, `priority`, `description`, `match_source_types`,
     `match_severity_min`, `action_config`, `created_by`)
VALUES
    (
        'OOTB - SNMP Link Down Correlation',
        'CORRELATION', 10,
        'Correlates SNMPv2-MIB::linkDown traps from the same device within 5 minutes',
        '["TRAP"]', 3,
        '{"window_seconds": 300, "group_by": ["source_ip", "event_type_oid"], "max_events": 100}',
        'system'
    ),
    (
        'OOTB - Maintenance Window Suppression',
        'SUPPRESSION', 5,
        'Suppresses all events during scheduled maintenance windows',
        '["TRAP","SYSLOG","SPECTRUM"]', NULL,
        '{"check_maintenance_calendar": true}',
        'system'
    ),
    (
        'OOTB - Critical Alarm PagerDuty Escalation',
        'ESCALATION', 20,
        'Escalates CRITICAL severity events to PagerDuty',
        '["TRAP","SPECTRUM"]', 5,
        '{"target": "pagerduty", "routing_key": "${PAGERDUTY_ROUTING_KEY}", "severity_map": {"5": "critical"}}',
        'system'
    ),
    (
        'OOTB - Site Code Enrichment',
        'ENRICHMENT', 50,
        'Enriches events with site_code and device_tier based on IP subnet',
        '["TRAP","SYSLOG","SPECTRUM","REST"]', NULL,
        '{"lookup": "ip_to_site_table", "fields": ["site_code", "device_tier", "owner_team"]}',
        'system'
    );
--rollback DELETE FROM `event_policy` WHERE created_by = 'system';
