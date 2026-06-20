-- liquibase formatted sql
-- ============================================================
-- DX NetOps Portal Schema — PostgreSQL 15
-- ============================================================
-- The DX NetOps Portal (Unified Management Portal / UMP) uses
-- PostgreSQL as its primary configuration and identity store
-- for containerized/cloud-native deployments.
--
-- Schema: portal
-- This schema stores:
--   • User accounts and profile information
--   • Role-Based Access Control (RBAC) definitions
--   • Permission assignments (role → resource → action)
--   • SSO configuration (SAML 2.0, LDAP/AD integration)
--   • OAuth 2.0 client registrations
--
-- PostgreSQL 15 features used:
--   • gen_random_uuid() for UUID generation (no extension needed)
--   • JSONB for flexible metadata storage
--   • Partial indexes for soft-delete patterns
--   • Generated columns for derived fields
-- ============================================================

-- ------------------------------------------------------------
-- Changeset 001: Create portal schema
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-20-001 dbms:postgresql context:dev,staging,prod labels:release-24.2
--comment Create portal schema for DX NetOps Unified Management Portal
CREATE SCHEMA IF NOT EXISTS portal;

COMMENT ON SCHEMA portal IS
    'DX NetOps Unified Management Portal — user identity, RBAC, SSO, and OAuth configuration';
--rollback DROP SCHEMA IF EXISTS portal CASCADE;

-- ------------------------------------------------------------
-- Changeset 002: roles table
-- Defines the RBAC roles available in DX NetOps Portal.
-- System roles are built-in and cannot be deleted.
-- Custom roles are created by administrators.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-20-002 dbms:postgresql context:dev,staging,prod labels:release-24.2
--comment Create roles table — RBAC role definitions for DX NetOps Portal
CREATE TABLE portal.roles (
    role_id         UUID            NOT NULL DEFAULT gen_random_uuid(),
    role_name       VARCHAR(100)    NOT NULL,
    display_name    VARCHAR(255)    NOT NULL,
    description     TEXT            NULL,
    role_type       VARCHAR(20)     NOT NULL DEFAULT 'CUSTOM'
                        CONSTRAINT ck_role_type CHECK (role_type IN ('SYSTEM', 'CUSTOM', 'TEMPLATE')),
    is_system_role  BOOLEAN         NOT NULL DEFAULT FALSE,
    is_enabled      BOOLEAN         NOT NULL DEFAULT TRUE,
    permissions     JSONB           NULL     -- Cached permission snapshot for fast auth checks
                        COMMENT ON COLUMN portal.roles.permissions IS
                            'Snapshot of granted permissions as JSON array for JWT claim embedding',
    metadata        JSONB           NULL,
    created_by      VARCHAR(100)    NOT NULL DEFAULT 'system',
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    deleted_at      TIMESTAMPTZ     NULL,    -- Soft delete

    CONSTRAINT pk_roles PRIMARY KEY (role_id),
    CONSTRAINT uq_role_name UNIQUE (role_name)
);

CREATE INDEX idx_roles_type ON portal.roles (role_type) WHERE deleted_at IS NULL;
CREATE INDEX idx_roles_enabled ON portal.roles (is_enabled) WHERE deleted_at IS NULL;
CREATE INDEX idx_roles_name_gin ON portal.roles USING gin (to_tsvector('english', role_name || ' ' || display_name));

COMMENT ON TABLE portal.roles IS 'RBAC role definitions — system and custom roles for DX NetOps Portal';
--rollback DROP TABLE IF EXISTS portal.roles CASCADE;

-- ------------------------------------------------------------
-- Changeset 003: permissions table
-- Granular permission definitions.
-- Format: resource_type:action  (e.g. DEVICE:READ, ALARM:ACKNOWLEDGE)
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-20-003 dbms:postgresql context:dev,staging,prod labels:release-24.2
--comment Create permissions table — granular resource:action permission registry
CREATE TABLE portal.permissions (
    permission_id   UUID            NOT NULL DEFAULT gen_random_uuid(),
    permission_name VARCHAR(150)    NOT NULL,  -- e.g. DEVICE:READ
    resource_type   VARCHAR(50)     NOT NULL,  -- DEVICE, ALARM, REPORT, USER, POLICY, FLOW
    action          VARCHAR(50)     NOT NULL,  -- READ, WRITE, DELETE, EXECUTE, ACKNOWLEDGE
    display_name    VARCHAR(255)    NOT NULL,
    description     TEXT            NULL,
    category        VARCHAR(50)     NULL,      -- NETWORK_OPS, REPORTING, ADMIN, SECURITY
    is_sensitive    BOOLEAN         NOT NULL DEFAULT FALSE,  -- Flag for admin-only permissions
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW(),

    CONSTRAINT pk_permissions PRIMARY KEY (permission_id),
    CONSTRAINT uq_permission_name UNIQUE (permission_name),
    CONSTRAINT uq_permission_resource_action UNIQUE (resource_type, action)
);

CREATE INDEX idx_perms_resource ON portal.permissions (resource_type);
CREATE INDEX idx_perms_category ON portal.permissions (category);

COMMENT ON TABLE portal.permissions IS 'Granular permission registry — resource_type:action pairs for DX NetOps RBAC';
--rollback DROP TABLE IF EXISTS portal.permissions CASCADE;

-- ------------------------------------------------------------
-- Changeset 004: role_permissions junction table
-- Maps roles to their granted permissions.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-20-004 dbms:postgresql context:dev,staging,prod labels:release-24.2
--comment Create role_permissions junction table — role to permission assignments
CREATE TABLE portal.role_permissions (
    role_id         UUID            NOT NULL,
    permission_id   UUID            NOT NULL,
    granted_by      VARCHAR(100)    NOT NULL DEFAULT 'system',
    granted_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW(),

    CONSTRAINT pk_role_permissions PRIMARY KEY (role_id, permission_id),

    CONSTRAINT fk_rp_role
        FOREIGN KEY (role_id)
        REFERENCES portal.roles (role_id)
        ON DELETE CASCADE,

    CONSTRAINT fk_rp_permission
        FOREIGN KEY (permission_id)
        REFERENCES portal.permissions (permission_id)
        ON DELETE CASCADE
);

CREATE INDEX idx_rp_permission ON portal.role_permissions (permission_id);

COMMENT ON TABLE portal.role_permissions IS 'Role-to-permission assignments for DX NetOps RBAC';
--rollback DROP TABLE IF EXISTS portal.role_permissions CASCADE;

-- ------------------------------------------------------------
-- Changeset 005: users table
-- Portal user accounts. Passwords are hashed with bcrypt/Argon2.
-- External identity providers (LDAP, SAML, OIDC) are linked
-- via the auth_provider and auth_provider_id columns.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-20-005 dbms:postgresql context:dev,staging,prod labels:release-24.2
--comment Create users table — DX NetOps Portal user accounts with SSO support
CREATE TABLE portal.users (
    user_id             UUID            NOT NULL DEFAULT gen_random_uuid(),
    username            VARCHAR(100)    NOT NULL,
    email               VARCHAR(255)    NOT NULL,
    first_name          VARCHAR(100)    NULL,
    last_name           VARCHAR(100)    NULL,
    display_name        VARCHAR(255)    GENERATED ALWAYS AS
                            (COALESCE(first_name || ' ' || last_name, username)) STORED,
    password_hash       VARCHAR(255)    NULL,   -- NULL for SSO-only accounts
    password_changed_at TIMESTAMPTZ     NULL,
    auth_provider       VARCHAR(30)     NOT NULL DEFAULT 'LOCAL'
                            CONSTRAINT ck_auth_provider CHECK
                                (auth_provider IN ('LOCAL', 'LDAP', 'SAML', 'OIDC', 'RADIUS')),
    auth_provider_id    VARCHAR(500)    NULL,   -- External provider's user identifier
    sso_config_id       UUID            NULL,   -- FK → sso_config.sso_config_id
    is_active           BOOLEAN         NOT NULL DEFAULT TRUE,
    is_locked           BOOLEAN         NOT NULL DEFAULT FALSE,
    lock_reason         VARCHAR(255)    NULL,
    failed_login_count  SMALLINT        NOT NULL DEFAULT 0,
    last_login_at       TIMESTAMPTZ     NULL,
    last_login_ip       VARCHAR(45)     NULL,
    mfa_enabled         BOOLEAN         NOT NULL DEFAULT FALSE,
    mfa_secret          VARCHAR(255)    NULL,   -- TOTP secret (encrypted)
    mfa_backup_codes    JSONB           NULL,   -- Hashed backup codes
    timezone            VARCHAR(100)    NOT NULL DEFAULT 'UTC',
    locale              VARCHAR(20)     NOT NULL DEFAULT 'en-US',
    preferences         JSONB           NULL,   -- UI preferences (theme, dashboard layout, etc.)
    metadata            JSONB           NULL,   -- Extensible user metadata
    created_by          VARCHAR(100)    NOT NULL DEFAULT 'system',
    created_at          TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    deleted_at          TIMESTAMPTZ     NULL,

    CONSTRAINT pk_users PRIMARY KEY (user_id),
    CONSTRAINT uq_username UNIQUE (username),
    CONSTRAINT uq_email UNIQUE (email)
);

CREATE INDEX idx_users_email ON portal.users (lower(email)) WHERE deleted_at IS NULL;
CREATE INDEX idx_users_auth_provider ON portal.users (auth_provider, auth_provider_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_users_active ON portal.users (is_active, is_locked) WHERE deleted_at IS NULL;
CREATE INDEX idx_users_last_login ON portal.users (last_login_at DESC NULLS LAST) WHERE deleted_at IS NULL;

COMMENT ON TABLE portal.users IS 'DX NetOps Portal user accounts — supports LOCAL, LDAP, SAML, OIDC, RADIUS auth';
--rollback DROP TABLE IF EXISTS portal.users CASCADE;

-- ------------------------------------------------------------
-- Changeset 006: user_roles junction table
-- Assigns roles to users. A user can have multiple roles.
-- Scope_id allows roles to be scoped to a specific tenant
-- or landscape in multi-tenant deployments.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-20-006 dbms:postgresql context:dev,staging,prod labels:release-24.2
--comment Create user_roles junction table — user to role assignments with scope support
CREATE TABLE portal.user_roles (
    user_id         UUID            NOT NULL,
    role_id         UUID            NOT NULL,
    scope_type      VARCHAR(30)     NULL,       -- GLOBAL, LANDSCAPE, SITE
    scope_id        VARCHAR(100)    NULL,       -- Landscape or site ID for scoped roles
    assigned_by     VARCHAR(100)    NOT NULL DEFAULT 'system',
    assigned_at     TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    expires_at      TIMESTAMPTZ     NULL,       -- For temporary role grants

    CONSTRAINT pk_user_roles PRIMARY KEY (user_id, role_id, COALESCE(scope_id, ''::VARCHAR)),

    CONSTRAINT fk_ur_user
        FOREIGN KEY (user_id)
        REFERENCES portal.users (user_id)
        ON DELETE CASCADE,

    CONSTRAINT fk_ur_role
        FOREIGN KEY (role_id)
        REFERENCES portal.roles (role_id)
        ON DELETE CASCADE
);

CREATE INDEX idx_ur_role ON portal.user_roles (role_id);
CREATE INDEX idx_ur_scope ON portal.user_roles (scope_type, scope_id) WHERE scope_id IS NOT NULL;

COMMENT ON TABLE portal.user_roles IS 'User-to-role assignments — supports global and scoped (landscape/site) role grants';
--rollback DROP TABLE IF EXISTS portal.user_roles CASCADE;

-- ------------------------------------------------------------
-- Changeset 007: sso_config table
-- SAML 2.0 / LDAP / OIDC identity provider configurations.
-- Supports multiple IdPs (enterprise multi-tenant deployments).
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-20-007 dbms:postgresql context:dev,staging,prod labels:release-24.2
--comment Create sso_config table — SAML 2.0, LDAP, OIDC identity provider configurations
CREATE TABLE portal.sso_config (
    sso_config_id       UUID            NOT NULL DEFAULT gen_random_uuid(),
    config_name         VARCHAR(100)    NOT NULL,   -- e.g. "Corporate ADFS", "Okta"
    provider_type       VARCHAR(20)     NOT NULL
                            CONSTRAINT ck_sso_provider_type CHECK
                                (provider_type IN ('SAML', 'LDAP', 'OIDC', 'RADIUS')),
    is_enabled          BOOLEAN         NOT NULL DEFAULT TRUE,
    is_default          BOOLEAN         NOT NULL DEFAULT FALSE,  -- Used as default IdP at login

    -- SAML-specific fields
    saml_idp_metadata_url   VARCHAR(500) NULL,
    saml_idp_metadata_xml   TEXT         NULL,  -- Inline IdP metadata XML
    saml_sp_entity_id       VARCHAR(500) NULL,
    saml_assertion_consumer_url VARCHAR(500) NULL,
    saml_nameid_format      VARCHAR(255) NULL,
    saml_signing_cert       TEXT         NULL,
    saml_attribute_mapping  JSONB        NULL,  -- Maps SAML attributes to Portal user fields

    -- LDAP-specific fields
    ldap_server_url         VARCHAR(255) NULL,  -- ldap://dc1.corp.example.com:389
    ldap_bind_dn            VARCHAR(500) NULL,
    ldap_bind_password      VARCHAR(255) NULL,  -- Encrypted
    ldap_base_dn            VARCHAR(500) NULL,
    ldap_user_search_filter VARCHAR(500) NULL,
    ldap_group_search_base  VARCHAR(500) NULL,
    ldap_group_attribute    VARCHAR(100) NULL,
    ldap_use_ssl            BOOLEAN      NOT NULL DEFAULT FALSE,

    -- OIDC-specific fields
    oidc_issuer_url         VARCHAR(500) NULL,
    oidc_client_id          VARCHAR(255) NULL,
    oidc_client_secret      VARCHAR(255) NULL,  -- Encrypted
    oidc_scopes             JSONB        NULL,  -- ["openid","profile","email","groups"]
    oidc_jwks_uri           VARCHAR(500) NULL,

    -- Common config
    auto_provision_users    BOOLEAN      NOT NULL DEFAULT TRUE,
    default_role_id         UUID         NULL,  -- Auto-assign this role to new SSO users
    session_max_age_minutes INT          NOT NULL DEFAULT 480,  -- 8 hours
    metadata                JSONB        NULL,
    created_by              VARCHAR(100) NOT NULL DEFAULT 'admin',
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),

    CONSTRAINT pk_sso_config PRIMARY KEY (sso_config_id),
    CONSTRAINT uq_sso_config_name UNIQUE (config_name)
);

CREATE INDEX idx_sso_provider_type ON portal.sso_config (provider_type) WHERE is_enabled = TRUE;

COMMENT ON TABLE portal.sso_config IS 'SSO identity provider configurations — SAML 2.0, LDAP/AD, OIDC, RADIUS';
--rollback DROP TABLE IF EXISTS portal.sso_config CASCADE;

-- ------------------------------------------------------------
-- Changeset 008: oauth_clients table
-- OAuth 2.0 client applications authorized to access the
-- DX NetOps REST API. Used by automation tools, Ansible
-- playbooks, and third-party integrations.
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-20-008 dbms:postgresql context:dev,staging,prod labels:release-24.2
--comment Create oauth_clients table — OAuth 2.0 client app registrations
CREATE TABLE portal.oauth_clients (
    client_id           UUID            NOT NULL DEFAULT gen_random_uuid(),
    client_name         VARCHAR(255)    NOT NULL,
    client_secret_hash  VARCHAR(255)    NOT NULL,   -- bcrypt-hashed client secret
    client_type         VARCHAR(20)     NOT NULL DEFAULT 'CONFIDENTIAL'
                            CONSTRAINT ck_client_type CHECK (client_type IN ('CONFIDENTIAL', 'PUBLIC')),
    grant_types         JSONB           NOT NULL DEFAULT '["client_credentials"]',
    redirect_uris       JSONB           NULL,       -- Required for authorization_code flow
    scopes              JSONB           NOT NULL DEFAULT '["netops:read"]',
    is_enabled          BOOLEAN         NOT NULL DEFAULT TRUE,
    token_validity_sec  INT             NOT NULL DEFAULT 3600,    -- 1 hour
    refresh_token_validity_sec INT      NULL,                     -- NULL = no refresh token
    allowed_ips         JSONB           NULL,   -- IP whitelist for API clients
    owner_user_id       UUID            NULL,   -- Portal user who owns this client
    description         TEXT            NULL,
    metadata            JSONB           NULL,
    created_at          TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    last_used_at        TIMESTAMPTZ     NULL,

    CONSTRAINT pk_oauth_clients PRIMARY KEY (client_id),
    CONSTRAINT uq_oauth_client_name UNIQUE (client_name)
);

CREATE INDEX idx_oauth_clients_enabled ON portal.oauth_clients (is_enabled);
CREATE INDEX idx_oauth_clients_owner ON portal.oauth_clients (owner_user_id) WHERE owner_user_id IS NOT NULL;

COMMENT ON TABLE portal.oauth_clients IS 'OAuth 2.0 client registrations for DX NetOps REST API access';
--rollback DROP TABLE IF EXISTS portal.oauth_clients CASCADE;

-- ------------------------------------------------------------
-- Changeset 009: Seed system roles and default permissions
-- ------------------------------------------------------------
--changeset platform-dba:2024-03-20-009 dbms:postgresql context:dev,staging,prod labels:release-24.2
--comment Seed default RBAC roles and permissions for DX NetOps
INSERT INTO portal.roles (role_name, display_name, description, role_type, is_system_role)
VALUES
    ('NETOPS_ADMIN',    'NetOps Administrator',   'Full administrative access to all DX NetOps functions', 'SYSTEM', TRUE),
    ('NETOPS_OPERATOR', 'NetOps Operator',        'Operational access: view and acknowledge alarms, run reports', 'SYSTEM', TRUE),
    ('NETOPS_VIEWER',   'NetOps Read-Only Viewer', 'Read-only access to dashboards and reports', 'SYSTEM', TRUE),
    ('REPORT_MANAGER',  'Report Manager',         'Create, run, and schedule reports', 'SYSTEM', TRUE),
    ('SECURITY_AUDITOR','Security Auditor',        'Read access to audit logs and user management', 'SYSTEM', TRUE);

INSERT INTO portal.permissions (permission_name, resource_type, action, display_name, category)
VALUES
    ('DEVICE:READ',           'DEVICE',  'READ',        'View Devices',             'NETWORK_OPS'),
    ('DEVICE:WRITE',          'DEVICE',  'WRITE',       'Modify Devices',           'NETWORK_OPS'),
    ('ALARM:READ',            'ALARM',   'READ',        'View Alarms',              'NETWORK_OPS'),
    ('ALARM:ACKNOWLEDGE',     'ALARM',   'ACKNOWLEDGE', 'Acknowledge Alarms',       'NETWORK_OPS'),
    ('ALARM:CLEAR',           'ALARM',   'CLEAR',       'Clear Alarms',             'NETWORK_OPS'),
    ('REPORT:READ',           'REPORT',  'READ',        'View Reports',             'REPORTING'),
    ('REPORT:EXECUTE',        'REPORT',  'EXECUTE',     'Run Reports',              'REPORTING'),
    ('REPORT:WRITE',          'REPORT',  'WRITE',       'Create/Modify Reports',    'REPORTING'),
    ('USER:READ',             'USER',    'READ',        'View Users',               'ADMIN'),
    ('USER:WRITE',            'USER',    'WRITE',       'Create/Modify Users',      'ADMIN'),
    ('USER:DELETE',           'USER',    'DELETE',      'Delete Users',             'ADMIN'),
    ('POLICY:READ',           'POLICY',  'READ',        'View Event Policies',      'NETWORK_OPS'),
    ('POLICY:WRITE',          'POLICY',  'WRITE',       'Create/Modify Policies',   'NETWORK_OPS'),
    ('FLOW:READ',             'FLOW',    'READ',        'View NetOps Flow Data',    'NETWORK_OPS'),
    ('AUDIT:READ',            'AUDIT',   'READ',        'View Audit Logs',          'SECURITY'),
    ('SYSTEM:ADMIN',          'SYSTEM',  'ADMIN',       'Full System Administration','ADMIN');
--rollback DELETE FROM portal.role_permissions; DELETE FROM portal.permissions; DELETE FROM portal.roles WHERE is_system_role = TRUE;
