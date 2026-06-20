-- =============================================================================
-- V1__Create_SRMDB_Schema.sql
-- DX NetOps SRMDB - Initial Schema
-- Creates core tables for device inventory, alarms, and reporting.
-- =============================================================================

-- ── device ───────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS device (
    id               BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    hostname         VARCHAR(255)     NOT NULL,
    ip_address       VARCHAR(45)      NOT NULL COMMENT 'Supports IPv4 and IPv6',
    model_handle     VARCHAR(50)      NULL     COMMENT 'SpectroSERVER model handle for correlation',
    device_type      VARCHAR(100)     NOT NULL DEFAULT 'Unknown',
    vendor           VARCHAR(100)     NULL,
    os_version       VARCHAR(255)     NULL,
    snmp_version     TINYINT UNSIGNED NOT NULL DEFAULT 2 COMMENT '1=SNMPv1, 2=SNMPv2c, 3=SNMPv3',
    snmp_community   VARCHAR(100)     NULL     COMMENT 'Encrypted at application layer',
    polling_interval INT UNSIGNED     NOT NULL DEFAULT 300 COMMENT 'Seconds between polls',
    status           ENUM('up','down','maintenance','unknown') NOT NULL DEFAULT 'unknown',
    last_seen        DATETIME(3)      NULL,
    created_at       DATETIME(3)      NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    updated_at       DATETIME(3)      NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    UNIQUE  KEY uq_device_hostname    (hostname),
    UNIQUE  KEY uq_device_ip          (ip_address),
    INDEX   idx_device_status         (status),
    INDEX   idx_device_type           (device_type),
    INDEX   idx_device_last_seen      (last_seen),
    INDEX   idx_device_model_handle   (model_handle)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Network device inventory — synced from SpectroSERVER via REST API';

-- ── interface ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS interface (
    id           BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    device_id    BIGINT UNSIGNED NOT NULL,
    if_index     INT UNSIGNED    NOT NULL COMMENT 'SNMP ifIndex',
    if_name      VARCHAR(100)    NOT NULL COMMENT 'e.g. GigabitEthernet0/0/1',
    if_alias     VARCHAR(255)    NULL     COMMENT 'Human-readable description from ifAlias',
    if_descr     VARCHAR(255)    NULL     COMMENT 'SNMP ifDescr',
    if_speed     BIGINT UNSIGNED NULL     COMMENT 'Interface speed in bps',
    if_type      VARCHAR(50)     NULL     COMMENT 'IANA ifType: ethernetCsmacd, softwareLoopback...',
    admin_status ENUM('up','down','testing') NOT NULL DEFAULT 'up',
    oper_status  ENUM('up','down','testing','unknown','dormant','notPresent','lowerLayerDown')
                                 NOT NULL DEFAULT 'unknown',
    created_at   DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    updated_at   DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    UNIQUE  KEY uq_interface_device_index (device_id, if_index),
    INDEX   idx_interface_device_id       (device_id),
    INDEX   idx_interface_oper_status     (oper_status),
    CONSTRAINT fk_interface_device
        FOREIGN KEY (device_id) REFERENCES device (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Network interface inventory per device';

-- ── alarm ────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS alarm (
    id               BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    device_id        BIGINT UNSIGNED NOT NULL,
    interface_id     BIGINT UNSIGNED NULL,
    alarm_type       VARCHAR(100)    NOT NULL COMMENT 'e.g. InterfaceDown, CpuThreshold, LinkDown',
    severity         TINYINT UNSIGNED NOT NULL DEFAULT 3
                     COMMENT '1=Critical 2=Major 3=Minor 4=Warning 5=Info',
    message          TEXT            NOT NULL,
    acknowledged     TINYINT(1)      NOT NULL DEFAULT 0,
    acknowledged_by  VARCHAR(255)    NULL,
    acknowledged_at  DATETIME(3)     NULL,
    first_occurrence DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    last_occurrence  DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    occurrence_count INT UNSIGNED    NOT NULL DEFAULT 1,
    created_at       DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    updated_at       DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    INDEX  idx_alarm_device_id        (device_id),
    INDEX  idx_alarm_severity         (severity),
    INDEX  idx_alarm_acknowledged     (acknowledged),
    INDEX  idx_alarm_type             (alarm_type),
    INDEX  idx_alarm_created_at       (created_at),
    INDEX  idx_alarm_device_severity  (device_id, severity, acknowledged),
    CONSTRAINT fk_alarm_device
        FOREIGN KEY (device_id)    REFERENCES device    (id) ON DELETE CASCADE,
    CONSTRAINT fk_alarm_interface
        FOREIGN KEY (interface_id) REFERENCES interface (id) ON DELETE SET NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Active alarms. Cleared alarms are moved to alarm_history.';

-- ── alarm_history ─────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS alarm_history (
    id               BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    alarm_id         BIGINT UNSIGNED NOT NULL COMMENT 'Original alarm.id',
    device_id        BIGINT UNSIGNED NOT NULL,
    interface_id     BIGINT UNSIGNED NULL,
    alarm_type       VARCHAR(100)    NOT NULL,
    severity         TINYINT UNSIGNED NOT NULL,
    message          TEXT            NOT NULL,
    acknowledged_by  VARCHAR(255)    NULL,
    acknowledged_at  DATETIME(3)     NULL,
    first_occurrence DATETIME(3)     NOT NULL,
    last_occurrence  DATETIME(3)     NOT NULL,
    occurrence_count INT UNSIGNED    NOT NULL DEFAULT 1,
    duration_seconds INT UNSIGNED    NULL     COMMENT 'Total alarm duration in seconds',
    cleared_at       DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    created_at       DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    INDEX  idx_ah_device_id    (device_id),
    INDEX  idx_ah_alarm_type   (alarm_type),
    INDEX  idx_ah_cleared_at   (cleared_at),
    INDEX  idx_ah_severity     (severity)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Historical alarm records (cleared alarms). Used for MTTR/SLA reporting.';

-- ── report_schedule ───────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS report_schedule (
    id              BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    report_name     VARCHAR(255)     NOT NULL,
    report_type     ENUM('pdf','csv','html','xlsx') NOT NULL DEFAULT 'pdf',
    report_template VARCHAR(100)     NOT NULL COMMENT 'Template name in Report Manager',
    schedule_cron   VARCHAR(100)     NOT NULL COMMENT 'Quartz cron expression: 0 0 6 * * MON-FRI',
    recipients      JSON             NOT NULL COMMENT 'Array of email addresses',
    filter_params   JSON             NULL     COMMENT 'Report-specific filter parameters',
    enabled         TINYINT(1)       NOT NULL DEFAULT 1,
    last_run_at     DATETIME(3)      NULL,
    last_run_status ENUM('success','failure','running') NULL,
    created_by      VARCHAR(255)     NOT NULL,
    created_at      DATETIME(3)      NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    updated_at      DATETIME(3)      NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
    PRIMARY KEY (id),
    INDEX  idx_rs_enabled     (enabled),
    INDEX  idx_rs_created_by  (created_by)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='Scheduled report configuration for DX NetOps Report Manager';
