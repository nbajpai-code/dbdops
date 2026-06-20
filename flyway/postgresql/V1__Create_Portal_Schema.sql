-- =============================================================================
-- V1__Create_Portal_Schema.sql
-- DX NetOps Portal — PostgreSQL Schema
-- User management, RBAC, and SSO configuration.
-- =============================================================================

-- Enable UUID extension
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- ── users ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS users (
    id              UUID        NOT NULL DEFAULT gen_random_uuid(),
    username        VARCHAR(255) NOT NULL,
    email           VARCHAR(255) NOT NULL,
    password_hash   VARCHAR(255) NULL     -- NULL for SSO-only users
                    CONSTRAINT chk_users_password CHECK (
                        password_hash IS NULL OR length(password_hash) >= 60
                    ),
    full_name       VARCHAR(255) NULL,
    department      VARCHAR(255) NULL,
    phone           VARCHAR(50)  NULL,
    is_active       BOOLEAN      NOT NULL DEFAULT TRUE,
    is_locked       BOOLEAN      NOT NULL DEFAULT FALSE,
    failed_attempts SMALLINT     NOT NULL DEFAULT 0,
    last_login_at   TIMESTAMPTZ  NULL,
    password_changed_at TIMESTAMPTZ NULL,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT pk_users         PRIMARY KEY (id),
    CONSTRAINT uq_users_username UNIQUE (username),
    CONSTRAINT uq_users_email   UNIQUE (email)
);

CREATE INDEX idx_users_active     ON users (is_active);
CREATE INDEX idx_users_department ON users (department);
CREATE INDEX idx_users_email      ON users (email);

COMMENT ON TABLE users IS 'DX NetOps Portal user accounts (local + SSO-federated)';
COMMENT ON COLUMN users.password_hash IS 'bcrypt hash. NULL means user authenticates via SSO only.';

-- ── roles ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS roles (
    id          SERIAL       NOT NULL,
    role_name   VARCHAR(100) NOT NULL,
    description TEXT         NULL,
    permissions JSONB        NOT NULL DEFAULT '{}'
                COMMENT '{"alarms":["read","ack","close"],"reports":["read","create"],"admin":[]}',
    is_system   BOOLEAN      NOT NULL DEFAULT FALSE
                COMMENT 'System roles cannot be deleted',
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT pk_roles        PRIMARY KEY (id),
    CONSTRAINT uq_roles_name   UNIQUE (role_name)
);

CREATE INDEX idx_roles_permissions ON roles USING GIN (permissions);

-- Seed default system roles
INSERT INTO roles (role_name, description, permissions, is_system) VALUES
('admin',    'Full administrative access',
 '{"alarms":["read","ack","close","delete"],"reports":["read","create","delete"],"admin":["read","write"],"devices":["read","write"]}',
 TRUE),
('operator', 'Network operations center operator',
 '{"alarms":["read","ack","close"],"reports":["read","create"],"devices":["read"]}',
 TRUE),
('viewer',   'Read-only access to dashboards and reports',
 '{"alarms":["read"],"reports":["read"],"devices":["read"]}',
 TRUE),
('report_admin', 'Report scheduling and management',
 '{"reports":["read","create","delete","schedule"]}',
 TRUE)
ON CONFLICT (role_name) DO NOTHING;

-- ── user_roles ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS user_roles (
    user_id    UUID    NOT NULL,
    role_id    INTEGER NOT NULL,
    granted_by UUID    NULL,
    granted_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT pk_user_roles  PRIMARY KEY (user_id, role_id),
    CONSTRAINT fk_ur_user     FOREIGN KEY (user_id)    REFERENCES users (id) ON DELETE CASCADE,
    CONSTRAINT fk_ur_role     FOREIGN KEY (role_id)    REFERENCES roles (id) ON DELETE CASCADE,
    CONSTRAINT fk_ur_granted  FOREIGN KEY (granted_by) REFERENCES users (id) ON DELETE SET NULL
);

CREATE INDEX idx_user_roles_role_id ON user_roles (role_id);

-- ── sso_config ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS sso_config (
    id            SERIAL       NOT NULL,
    provider_type VARCHAR(50)  NOT NULL CONSTRAINT chk_sso_type CHECK (provider_type IN ('saml','oidc','ldap')),
    provider_name VARCHAR(255) NOT NULL,
    display_name  VARCHAR(255) NOT NULL COMMENT 'Shown on login page, e.g. "Login with Okta"',
    config        JSONB        NOT NULL DEFAULT '{}',
    is_enabled    BOOLEAN      NOT NULL DEFAULT FALSE,
    is_default    BOOLEAN      NOT NULL DEFAULT FALSE,
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT pk_sso_config  PRIMARY KEY (id)
);

COMMENT ON COLUMN sso_config.config IS 'Provider config: SAML entity_id/metadata_url, OIDC client_id/issuer, LDAP bind_dn/base_dn';
