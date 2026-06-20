-- liquibase formatted sql
-- ============================================================
-- DX NetOps SRMDB Core Tables — MySQL 8.0
-- ============================================================
-- Service Reporting and Management Database (SRMDB) is the
-- primary relational store for:
--   • Discovered network devices and their interfaces
--   • Real-time and historical alarms from SpectroSERVER
--   • Scheduled report configurations
--
-- This changelog creates the foundational schema. All tables
-- use InnoDB engine with utf8mb4 charset for full Unicode
-- support (device hostnames, descriptions can be non-ASCII).
-- ============================================================

-- ------------------------------------------------------------
-- Changeset 001: Create schema (database) if not exists
-- Runs in all environments. Schema name: srmdb
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-01-001 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create the srmdb schema for DX NetOps Service Reporting Management DB
CREATE SCHEMA IF NOT EXISTS `srmdb`
    DEFAULT CHARACTER SET utf8mb4
    DEFAULT COLLATE utf8mb4_unicode_ci;

USE `srmdb`;
--rollback DROP SCHEMA IF EXISTS `srmdb`;

-- ------------------------------------------------------------
-- Changeset 002: device table
-- Central registry of all managed network devices discovered
-- by CA Spectrum / SpectroSERVER. Each device maps to a
-- SpectroSERVER model handle (model_handle) which is the
-- unique 32-bit identifier used internally by Spectrum.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-01-002 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create device table — central registry of managed network devices
CREATE TABLE `device` (
    `device_id`         BIGINT UNSIGNED     NOT NULL AUTO_INCREMENT    COMMENT 'Surrogate primary key',
    `model_handle`      INT UNSIGNED        NOT NULL                   COMMENT 'SpectroSERVER model handle (32-bit Spectrum ID)',
    `hostname`          VARCHAR(255)        NOT NULL                   COMMENT 'Fully qualified hostname or IP address',
    `ip_address`        VARCHAR(45)         NOT NULL                   COMMENT 'Primary management IP (IPv4 or IPv6)',
    `device_type`       VARCHAR(100)        NOT NULL                   COMMENT 'e.g. ROUTER, SWITCH, FIREWALL, SERVER',
    `model_type_name`   VARCHAR(255)        NULL                       COMMENT 'SpectroSERVER model type (e.g. CiscoRouter)',
    `vendor`            VARCHAR(100)        NULL                       COMMENT 'Hardware vendor: Cisco, Juniper, Arista, etc.',
    `os_version`        VARCHAR(100)        NULL                       COMMENT 'Firmware/OS version reported by SNMP sysDescr',
    `snmp_community`    VARCHAR(128)        NULL                       COMMENT 'SNMP v1/v2c community (encrypted at rest)',
    `snmp_version`      TINYINT UNSIGNED    NOT NULL DEFAULT 2         COMMENT '1=SNMPv1, 2=SNMPv2c, 3=SNMPv3',
    `condition`         TINYINT UNSIGNED    NOT NULL DEFAULT 0         COMMENT 'Spectrum condition: 0=OK, 1=MINOR, 2=MAJOR, 3=CRITICAL',
    `is_managed`        TINYINT(1)          NOT NULL DEFAULT 1         COMMENT '1=actively managed, 0=unmanaged/excluded',
    `landscape_handle`  INT UNSIGNED        NULL                       COMMENT 'SpectroSERVER landscape this device belongs to',
    `location`          VARCHAR(255)        NULL                       COMMENT 'Physical or logical location string',
    `site_code`         VARCHAR(50)         NULL                       COMMENT 'Site/datacenter identifier (e.g. DC-NYC-01)',
    `contact`           VARCHAR(255)        NULL                       COMMENT 'Device contact person from sysContact',
    `description`       TEXT                NULL                       COMMENT 'sysDescr or user-provided device description',
    `last_polled_at`    DATETIME            NULL                       COMMENT 'Timestamp of last successful SNMP poll',
    `discovered_at`     DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT 'When device was first discovered/imported',
    `updated_at`        DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    `created_by`        VARCHAR(100)        NOT NULL DEFAULT 'system'  COMMENT 'User or process that created this record',

    PRIMARY KEY (`device_id`),
    UNIQUE KEY `uq_device_model_handle` (`model_handle`),
    UNIQUE KEY `uq_device_ip_landscape` (`ip_address`, `landscape_handle`),
    KEY `idx_device_hostname` (`hostname`),
    KEY `idx_device_condition` (`condition`),
    KEY `idx_device_type` (`device_type`),
    KEY `idx_device_site` (`site_code`),
    KEY `idx_device_managed` (`is_managed`),
    KEY `idx_device_last_polled` (`last_polled_at`)

) ENGINE=InnoDB
  DEFAULT CHARSET=utf8mb4
  COLLATE=utf8mb4_unicode_ci
  COMMENT='Central registry of all managed network devices (SpectroSERVER model map)';
--rollback DROP TABLE IF EXISTS `device`;

-- ------------------------------------------------------------
-- Changeset 003: interface table
-- Network interfaces attached to managed devices.
-- Correlates with IF-MIB (ifIndex, ifDescr, ifSpeed, etc.)
-- SNMP data. Used heavily by NetOps Flow for ingress/egress
-- bandwidth utilization reports.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-01-003 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create interface table — device network interfaces linked to IF-MIB data
CREATE TABLE `interface` (
    `interface_id`      BIGINT UNSIGNED     NOT NULL AUTO_INCREMENT    COMMENT 'Surrogate primary key',
    `device_id`         BIGINT UNSIGNED     NOT NULL                   COMMENT 'FK → device.device_id',
    `if_index`          INT UNSIGNED        NOT NULL                   COMMENT 'SNMP ifIndex (IF-MIB)',
    `if_name`           VARCHAR(255)        NOT NULL                   COMMENT 'ifName (e.g. GigabitEthernet0/0)',
    `if_descr`          VARCHAR(255)        NULL                       COMMENT 'ifDescr — human-readable description',
    `if_alias`          VARCHAR(255)        NULL                       COMMENT 'ifAlias — operator-set label',
    `if_type`           INT UNSIGNED        NULL                       COMMENT 'ifType (IANAifType: 6=ethernetCsmacd)',
    `if_speed_bps`      BIGINT UNSIGNED     NULL                       COMMENT 'ifSpeed or ifHighSpeed in bps',
    `if_oper_status`    TINYINT UNSIGNED    NOT NULL DEFAULT 2         COMMENT '1=up, 2=down, 3=testing, 5=dormant',
    `if_admin_status`   TINYINT UNSIGNED    NOT NULL DEFAULT 1         COMMENT '1=up, 2=down',
    `ip_address`        VARCHAR(45)         NULL                       COMMENT 'Primary IP on this interface',
    `subnet_mask`       VARCHAR(45)         NULL                       COMMENT 'Subnet mask for this interface IP',
    `mac_address`       VARCHAR(17)         NULL                       COMMENT 'MAC address (AA:BB:CC:DD:EE:FF)',
    `duplex_mode`       VARCHAR(20)         NULL                       COMMENT 'full, half, auto',
    `vlan_id`           SMALLINT UNSIGNED   NULL                       COMMENT 'Native VLAN ID (802.1Q)',
    `is_uplink`         TINYINT(1)          NOT NULL DEFAULT 0         COMMENT '1=uplink/trunk port (used in topology)',
    `flow_enabled`      TINYINT(1)          NOT NULL DEFAULT 0         COMMENT '1=NetFlow/sFlow/IPFIX export enabled',
    `last_polled_at`    DATETIME            NULL,
    `updated_at`        DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    `created_at`        DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP,

    PRIMARY KEY (`interface_id`),
    UNIQUE KEY `uq_interface_device_ifindex` (`device_id`, `if_index`),
    KEY `idx_interface_device` (`device_id`),
    KEY `idx_interface_oper_status` (`if_oper_status`),
    KEY `idx_interface_flow_enabled` (`flow_enabled`),
    KEY `idx_interface_ip` (`ip_address`),

    CONSTRAINT `fk_interface_device`
        FOREIGN KEY (`device_id`)
        REFERENCES `device` (`device_id`)
        ON DELETE CASCADE
        ON UPDATE CASCADE

) ENGINE=InnoDB
  DEFAULT CHARSET=utf8mb4
  COLLATE=utf8mb4_unicode_ci
  COMMENT='Network interfaces per device; correlates with SNMP IF-MIB data';
--rollback DROP TABLE IF EXISTS `interface`;

-- ------------------------------------------------------------
-- Changeset 004: alarm table
-- Active alarms correlated from SpectroSERVER events.
-- SpectroSERVER fires alarms based on event processing rules.
-- This table represents the CURRENT alarm state; cleared alarms
-- are moved to alarm_history.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-01-004 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create alarm table — current active alarms from SpectroSERVER
CREATE TABLE `alarm` (
    `alarm_id`          BIGINT UNSIGNED     NOT NULL AUTO_INCREMENT    COMMENT 'Surrogate primary key',
    `spectrum_alarm_id` VARCHAR(100)        NOT NULL                   COMMENT 'SpectroSERVER native alarm UUID',
    `device_id`         BIGINT UNSIGNED     NOT NULL                   COMMENT 'FK → device.device_id',
    `interface_id`      BIGINT UNSIGNED     NULL                       COMMENT 'FK → interface.interface_id (NULL if device-level)',
    `severity`          TINYINT UNSIGNED    NOT NULL                   COMMENT '0=CLEAR, 1=MINOR, 2=MAJOR, 3=CRITICAL',
    `alarm_title`       VARCHAR(255)        NOT NULL                   COMMENT 'Short alarm title/name',
    `alarm_message`     TEXT                NULL                       COMMENT 'Full alarm message text',
    `event_type`        INT UNSIGNED        NULL                       COMMENT 'Spectrum event type (hex-encoded OID)',
    `cause_code`        VARCHAR(50)         NULL                       COMMENT 'Root cause code from event policy',
    `probable_cause`    VARCHAR(255)        NULL                       COMMENT 'ITU probable cause (linkDown, highUtilization, etc.)',
    `trouble_ticket_id` VARCHAR(100)        NULL                       COMMENT 'External ITSM ticket ID (ServiceNow, Jira)',
    `assigned_to`       VARCHAR(100)        NULL                       COMMENT 'Operator who has claimed this alarm',
    `acknowledged`      TINYINT(1)          NOT NULL DEFAULT 0         COMMENT '1=operator acknowledged',
    `ack_by`            VARCHAR(100)        NULL,
    `ack_at`            DATETIME            NULL,
    `first_occurrence`  DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT 'Timestamp of first alarm occurrence',
    `last_occurrence`   DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT 'Timestamp of most recent occurrence',
    `occurrence_count`  INT UNSIGNED        NOT NULL DEFAULT 1         COMMENT 'Number of times this alarm has fired',
    `source_ip`         VARCHAR(45)         NULL                       COMMENT 'IP from which the alarm/trap originated',
    `alarm_class`       VARCHAR(50)         NULL                       COMMENT 'Alarm class: NETWORK, SYSTEM, APPLICATION',
    `correlation_key`   VARCHAR(255)        NULL                       COMMENT 'Key used for deduplication/correlation',

    PRIMARY KEY (`alarm_id`),
    UNIQUE KEY `uq_alarm_spectrum_id` (`spectrum_alarm_id`),
    KEY `idx_alarm_device` (`device_id`),
    KEY `idx_alarm_severity` (`severity`),
    KEY `idx_alarm_acknowledged` (`acknowledged`),
    KEY `idx_alarm_first_occurrence` (`first_occurrence`),
    KEY `idx_alarm_last_occurrence` (`last_occurrence`),
    KEY `idx_alarm_correlation` (`correlation_key`),
    KEY `idx_alarm_class_severity` (`alarm_class`, `severity`),

    CONSTRAINT `fk_alarm_device`
        FOREIGN KEY (`device_id`)
        REFERENCES `device` (`device_id`)
        ON DELETE CASCADE,

    CONSTRAINT `fk_alarm_interface`
        FOREIGN KEY (`interface_id`)
        REFERENCES `interface` (`interface_id`)
        ON DELETE SET NULL

) ENGINE=InnoDB
  DEFAULT CHARSET=utf8mb4
  COLLATE=utf8mb4_unicode_ci
  COMMENT='Active alarms from SpectroSERVER; cleared alarms move to alarm_history';
--rollback DROP TABLE IF EXISTS `alarm`;

-- ------------------------------------------------------------
-- Changeset 005: alarm_history table
-- Historical record of all alarms that have been cleared.
-- Partitioned by month for efficient range queries in
-- DX NetOps Operations Intelligence reports.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-01-005 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create alarm_history table — cleared/historical alarms with monthly partitioning
CREATE TABLE `alarm_history` (
    `history_id`        BIGINT UNSIGNED     NOT NULL AUTO_INCREMENT    COMMENT 'Surrogate primary key',
    `alarm_id`          BIGINT UNSIGNED     NOT NULL                   COMMENT 'Original alarm_id before clearing',
    `spectrum_alarm_id` VARCHAR(100)        NOT NULL                   COMMENT 'SpectroSERVER native alarm UUID',
    `device_id`         BIGINT UNSIGNED     NOT NULL                   COMMENT 'Denormalized from alarm (device may be deleted)',
    `interface_id`      BIGINT UNSIGNED     NULL,
    `hostname`          VARCHAR(255)        NOT NULL                   COMMENT 'Denormalized hostname at time of alarm',
    `ip_address`        VARCHAR(45)         NOT NULL                   COMMENT 'Denormalized IP at time of alarm',
    `severity`          TINYINT UNSIGNED    NOT NULL,
    `alarm_title`       VARCHAR(255)        NOT NULL,
    `alarm_message`     TEXT                NULL,
    `event_type`        INT UNSIGNED        NULL,
    `cause_code`        VARCHAR(50)         NULL,
    `probable_cause`    VARCHAR(255)        NULL,
    `trouble_ticket_id` VARCHAR(100)        NULL,
    `assigned_to`       VARCHAR(100)        NULL,
    `acknowledged`      TINYINT(1)          NOT NULL DEFAULT 0,
    `ack_by`            VARCHAR(100)        NULL,
    `ack_at`            DATETIME            NULL,
    `first_occurrence`  DATETIME            NOT NULL,
    `last_occurrence`   DATETIME            NOT NULL,
    `cleared_at`        DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT 'When alarm was cleared',
    `cleared_by`        VARCHAR(100)        NULL                       COMMENT 'User or automated rule that cleared the alarm',
    `duration_seconds`  INT UNSIGNED        NULL                       COMMENT 'Total duration: cleared_at - first_occurrence',
    `occurrence_count`  INT UNSIGNED        NOT NULL DEFAULT 1,
    `alarm_class`       VARCHAR(50)         NULL,
    `correlation_key`   VARCHAR(255)        NULL,

    PRIMARY KEY (`history_id`, `cleared_at`),  -- Partition key must be in PK
    KEY `idx_ah_device` (`device_id`),
    KEY `idx_ah_severity` (`severity`),
    KEY `idx_ah_first_occurrence` (`first_occurrence`),
    KEY `idx_ah_cleared_at` (`cleared_at`),
    KEY `idx_ah_alarm_class` (`alarm_class`, `severity`),
    KEY `idx_ah_spectrum_id` (`spectrum_alarm_id`)

) ENGINE=InnoDB
  DEFAULT CHARSET=utf8mb4
  COLLATE=utf8mb4_unicode_ci
  COMMENT='Historical cleared alarms — partitioned by month for reporting'
  PARTITION BY RANGE (YEAR(cleared_at) * 100 + MONTH(cleared_at)) (
    PARTITION p_2024_01 VALUES LESS THAN (202402),
    PARTITION p_2024_02 VALUES LESS THAN (202403),
    PARTITION p_2024_03 VALUES LESS THAN (202404),
    PARTITION p_2024_04 VALUES LESS THAN (202405),
    PARTITION p_2024_05 VALUES LESS THAN (202406),
    PARTITION p_2024_06 VALUES LESS THAN (202407),
    PARTITION p_2024_07 VALUES LESS THAN (202408),
    PARTITION p_2024_08 VALUES LESS THAN (202409),
    PARTITION p_2024_09 VALUES LESS THAN (202410),
    PARTITION p_2024_10 VALUES LESS THAN (202411),
    PARTITION p_2024_11 VALUES LESS THAN (202412),
    PARTITION p_2024_12 VALUES LESS THAN (202501),
    PARTITION p_future   VALUES LESS THAN MAXVALUE
  );
--rollback DROP TABLE IF EXISTS `alarm_history`;

-- ------------------------------------------------------------
-- Changeset 006: report_schedule table
-- Stores configuration for scheduled DX NetOps reports.
-- DX NetOps Report Manager reads this table to trigger
-- report generation jobs (availability, MTTR, top-N, etc.)
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-01-006 dbms:mysql context:dev,staging,prod labels:release-24.2
--comment Create report_schedule table — DX NetOps Report Manager job definitions
CREATE TABLE `report_schedule` (
    `schedule_id`       BIGINT UNSIGNED     NOT NULL AUTO_INCREMENT    COMMENT 'Surrogate primary key',
    `schedule_name`     VARCHAR(255)        NOT NULL                   COMMENT 'Human-readable schedule name',
    `report_type`       VARCHAR(100)        NOT NULL                   COMMENT 'AVAILABILITY, MTTR, TOP_N_UTILIZATION, ALARM_SUMMARY, FLOW_REPORT',
    `report_format`     VARCHAR(20)         NOT NULL DEFAULT 'PDF'     COMMENT 'PDF, CSV, HTML, XLSX',
    `cron_expression`   VARCHAR(120)        NOT NULL                   COMMENT 'Quartz-compatible cron expression',
    `time_zone`         VARCHAR(100)        NOT NULL DEFAULT 'UTC'     COMMENT 'Report time zone (e.g. America/New_York)',
    `lookback_hours`    INT UNSIGNED        NOT NULL DEFAULT 24        COMMENT 'Reporting window: hours of data to include',
    `device_filter`     JSON                NULL                       COMMENT 'JSON filter for device scope (device_ids, site_codes, device_types)',
    `recipients`        JSON                NULL                       COMMENT 'JSON array of email addresses for delivery',
    `output_path`       VARCHAR(500)        NULL                       COMMENT 'Filesystem or S3 path for report output',
    `is_enabled`        TINYINT(1)          NOT NULL DEFAULT 1         COMMENT '1=active, 0=disabled',
    `last_run_at`       DATETIME            NULL                       COMMENT 'Timestamp of last successful run',
    `last_run_status`   VARCHAR(50)         NULL                       COMMENT 'SUCCESS, FAILED, RUNNING',
    `last_run_duration` INT UNSIGNED        NULL                       COMMENT 'Duration of last run in milliseconds',
    `created_by`        VARCHAR(100)        NOT NULL DEFAULT 'admin',
    `created_at`        DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP,
    `updated_at`        DATETIME            NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,

    PRIMARY KEY (`schedule_id`),
    UNIQUE KEY `uq_schedule_name` (`schedule_name`),
    KEY `idx_schedule_type` (`report_type`),
    KEY `idx_schedule_enabled` (`is_enabled`),
    KEY `idx_schedule_last_run` (`last_run_at`)

) ENGINE=InnoDB
  DEFAULT CHARSET=utf8mb4
  COLLATE=utf8mb4_unicode_ci
  COMMENT='DX NetOps Report Manager scheduled report definitions';
--rollback DROP TABLE IF EXISTS `report_schedule`;

-- ------------------------------------------------------------
-- Changeset 007: Seed default report schedules (dev/staging)
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-01-007 dbms:mysql context:dev,staging labels:release-24.2
--comment Seed default report schedules for dev and staging environments
INSERT INTO `report_schedule`
    (`schedule_name`, `report_type`, `report_format`, `cron_expression`,
     `time_zone`, `lookback_hours`, `created_by`)
VALUES
    ('Daily Device Availability',    'AVAILABILITY',       'PDF',  '0 0 6 * * ?', 'UTC', 24,  'system'),
    ('Weekly MTTR Summary',          'MTTR',               'XLSX', '0 0 7 ? * MON', 'UTC', 168, 'system'),
    ('Hourly Top-10 Utilization',    'TOP_N_UTILIZATION',  'CSV',  '0 0 * * * ?', 'UTC', 1,   'system'),
    ('Daily Alarm Summary',          'ALARM_SUMMARY',      'HTML', '0 0 8 * * ?', 'UTC', 24,  'system'),
    ('Weekly NetFlow Traffic Report','FLOW_REPORT',        'PDF',  '0 0 6 ? * MON', 'UTC', 168, 'system');
--rollback DELETE FROM `report_schedule` WHERE created_by = 'system';
