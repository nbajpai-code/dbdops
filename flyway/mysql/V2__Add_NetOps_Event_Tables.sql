-- =============================================================================
-- V2__Add_NetOps_Event_Tables.sql
-- DX NetOps Event Manager Schema
-- Adds event correlation and policy tables used by the Event Manager service.
-- =============================================================================

-- ── event_policy ─────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS event_policy (
    id               BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    policy_name      VARCHAR(255)    NOT NULL,
    description      TEXT            NULL,
    match_condition  JSON            NOT NULL
        COMMENT 'Filter: {"severity":{"gte":2},"device_type":"Router","alarm_type":"InterfaceDown"}',
    enabled          TINYINT(1)      NOT NULL DEFAULT 1,
    priority         INT             NOT NULL DEFAULT 100
        COMMENT 'Evaluation order — lower number = higher priority',
    created_by       VARCHAR(255)    NOT NULL,
    created_at       DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    updated_at       DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    UNIQUE KEY uq_policy_name (policy_name),
    INDEX  idx_ep_enabled      (enabled),
    INDEX  idx_ep_priority     (priority)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Event correlation policies evaluated against incoming alarms';

-- ── event_action ─────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS event_action (
    id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    policy_id     BIGINT UNSIGNED NOT NULL,
    action_type   ENUM('servicenow','email','webhook','suppress','escalate','pagerduty')
                                  NOT NULL,
    action_config JSON            NOT NULL
        COMMENT 'Action params: {"webhook_url":"...","template":"...","priority":"high"}',
    order_num     INT UNSIGNED    NOT NULL DEFAULT 1
        COMMENT 'Execution order within a policy',
    enabled       TINYINT(1)      NOT NULL DEFAULT 1,
    created_at    DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    INDEX  idx_ea_policy_id   (policy_id),
    INDEX  idx_ea_action_type (action_type),
    CONSTRAINT fk_action_policy
        FOREIGN KEY (policy_id) REFERENCES event_policy (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Actions triggered when an event_policy matches an incoming alarm';

-- ── event ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS event (
    id              BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    alarm_id        BIGINT UNSIGNED NOT NULL  COMMENT 'References srmdb.alarm.id (logical FK)',
    policy_id       BIGINT UNSIGNED NULL      COMMENT 'Matched policy, if any',
    device_id       BIGINT UNSIGNED NOT NULL,
    event_type      VARCHAR(100)    NOT NULL,
    severity        TINYINT UNSIGNED NOT NULL,
    payload         JSON            NULL      COMMENT 'Full alarm payload at event creation time',
    processed       TINYINT(1)      NOT NULL DEFAULT 0,
    processed_at    DATETIME(3)     NULL,
    external_ticket VARCHAR(255)    NULL      COMMENT 'ServiceNow/PagerDuty ticket ID',
    created_at      DATETIME(3)     NOT NULL  DEFAULT CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    INDEX  idx_event_alarm_id    (alarm_id),
    INDEX  idx_event_device_id   (device_id),
    INDEX  idx_event_processed   (processed),
    INDEX  idx_event_created_at  (created_at),
    INDEX  idx_event_severity    (severity)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Event records generated from alarms, pending or completed policy processing';

-- ── event_correlation ─────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS event_correlation (
    id                BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    parent_alarm_id   BIGINT UNSIGNED NOT NULL  COMMENT 'Root cause alarm ID',
    child_alarm_id    BIGINT UNSIGNED NOT NULL  COMMENT 'Symptom/related alarm ID',
    correlation_type  ENUM('root_cause','symptom','related') NOT NULL DEFAULT 'related',
    confidence_score  DECIMAL(5,2)    NULL      COMMENT '0.00-100.00 confidence %',
    created_at        DATETIME(3)     NOT NULL  DEFAULT CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    UNIQUE KEY uq_correlation_pair (parent_alarm_id, child_alarm_id),
    INDEX  idx_ec_parent_alarm  (parent_alarm_id),
    INDEX  idx_ec_child_alarm   (child_alarm_id),
    INDEX  idx_ec_type          (correlation_type)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Alarm correlation mappings — root cause to symptom relationships';

-- ── action_audit_log ──────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS action_audit_log (
    id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    event_id      BIGINT UNSIGNED NOT NULL,
    action_id     BIGINT UNSIGNED NULL,
    action_type   VARCHAR(50)     NOT NULL,
    status        ENUM('success','failure','skipped') NOT NULL,
    response_code INT             NULL      COMMENT 'HTTP response code for webhook/API actions',
    response_body TEXT            NULL,
    duration_ms   INT UNSIGNED    NULL      COMMENT 'Action execution duration in milliseconds',
    executed_at   DATETIME(3)     NOT NULL  DEFAULT CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    INDEX  idx_aal_event_id    (event_id),
    INDEX  idx_aal_executed_at (executed_at),
    INDEX  idx_aal_status      (status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Audit trail for all event actions (ServiceNow, email, webhook, etc.)';
