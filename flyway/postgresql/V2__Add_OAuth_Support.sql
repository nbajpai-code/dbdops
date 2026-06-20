-- =============================================================================
-- V2__Add_OAuth_Support.sql
-- DX NetOps Portal — OAuth 2.0 + API Key Support
-- Added in DX NetOps 21.x for modern authentication and API access.
-- =============================================================================

-- ── oauth_clients ─────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS oauth_clients (
    id              UUID         NOT NULL DEFAULT gen_random_uuid(),
    client_name     VARCHAR(255) NOT NULL,
    client_id       VARCHAR(100) NOT NULL,
    client_secret   VARCHAR(255) NOT NULL  COMMENT 'bcrypt hash of the actual secret',
    redirect_uris   JSONB        NOT NULL  DEFAULT '[]',
    grant_types     TEXT[]       NOT NULL  DEFAULT ARRAY['authorization_code'],
    scopes          TEXT[]       NOT NULL  DEFAULT ARRAY['read'],
    token_endpoint_auth_method VARCHAR(50) NOT NULL DEFAULT 'client_secret_basic',
    access_token_ttl  INTEGER    NOT NULL  DEFAULT 3600    COMMENT 'Seconds',
    refresh_token_ttl INTEGER    NOT NULL  DEFAULT 2592000 COMMENT 'Seconds (30 days)',
    is_confidential BOOLEAN      NOT NULL  DEFAULT TRUE,
    is_enabled      BOOLEAN      NOT NULL  DEFAULT TRUE,
    created_by      UUID         NULL,
    created_at      TIMESTAMPTZ  NOT NULL  DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL  DEFAULT NOW(),
    CONSTRAINT pk_oauth_clients     PRIMARY KEY (id),
    CONSTRAINT uq_oauth_client_id   UNIQUE (client_id),
    CONSTRAINT fk_oauth_created_by  FOREIGN KEY (created_by) REFERENCES users (id) ON DELETE SET NULL
);

CREATE INDEX idx_oauth_clients_enabled ON oauth_clients (is_enabled);
COMMENT ON TABLE oauth_clients IS 'OAuth 2.0 registered clients for DX NetOps REST API access';

-- ── oauth_tokens ──────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS oauth_tokens (
    id              UUID         NOT NULL DEFAULT gen_random_uuid(),
    client_id       UUID         NOT NULL,
    user_id         UUID         NULL  COMMENT 'NULL for client_credentials grant',
    token_type      VARCHAR(20)  NOT NULL DEFAULT 'access' CONSTRAINT chk_token_type CHECK (token_type IN ('access','refresh')),
    token_hash      VARCHAR(255) NOT NULL COMMENT 'SHA-256 hash of actual token',
    scopes          TEXT[]       NOT NULL DEFAULT ARRAY['read'],
    expires_at      TIMESTAMPTZ  NOT NULL,
    revoked         BOOLEAN      NOT NULL DEFAULT FALSE,
    revoked_at      TIMESTAMPTZ  NULL,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT pk_oauth_tokens    PRIMARY KEY (id),
    CONSTRAINT uq_oauth_token_hash UNIQUE (token_hash),
    CONSTRAINT fk_oauth_tok_client FOREIGN KEY (client_id) REFERENCES oauth_clients (id) ON DELETE CASCADE,
    CONSTRAINT fk_oauth_tok_user   FOREIGN KEY (user_id)   REFERENCES users (id) ON DELETE CASCADE
);

CREATE INDEX idx_oauth_tokens_expires  ON oauth_tokens (expires_at);
CREATE INDEX idx_oauth_tokens_user_id  ON oauth_tokens (user_id);
CREATE INDEX idx_oauth_tokens_revoked  ON oauth_tokens (revoked, expires_at);

-- ── api_keys ──────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS api_keys (
    id          UUID         NOT NULL DEFAULT gen_random_uuid(),
    user_id     UUID         NOT NULL,
    key_name    VARCHAR(255) NOT NULL  COMMENT 'User-friendly label, e.g. "CI/CD Pipeline Key"',
    key_hash    VARCHAR(255) NOT NULL  COMMENT 'SHA-256 hash of the actual API key',
    key_prefix  VARCHAR(8)   NOT NULL  COMMENT 'First 8 chars shown in UI, e.g. "dk_live_"',
    scopes      TEXT[]       NOT NULL  DEFAULT ARRAY['read'],
    expires_at  TIMESTAMPTZ  NULL      COMMENT 'NULL = never expires',
    last_used_at TIMESTAMPTZ NULL,
    is_active   BOOLEAN      NOT NULL  DEFAULT TRUE,
    created_at  TIMESTAMPTZ  NOT NULL  DEFAULT NOW(),
    CONSTRAINT pk_api_keys      PRIMARY KEY (id),
    CONSTRAINT uq_api_key_hash  UNIQUE (key_hash),
    CONSTRAINT fk_api_key_user  FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
);

CREATE INDEX idx_api_keys_user_id ON api_keys (user_id, is_active);
COMMENT ON TABLE api_keys IS 'Static API keys for programmatic access to DX NetOps REST APIs';

-- ── user_sessions ─────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS user_sessions (
    id              UUID         NOT NULL DEFAULT gen_random_uuid(),
    user_id         UUID         NOT NULL,
    session_token   VARCHAR(255) NOT NULL COMMENT 'SHA-256 hash',
    ip_address      INET         NULL,
    user_agent      TEXT         NULL,
    sso_provider    VARCHAR(100) NULL  COMMENT 'Which SSO provider was used, if any',
    expires_at      TIMESTAMPTZ  NOT NULL,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    last_active_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT pk_user_sessions  PRIMARY KEY (id),
    CONSTRAINT uq_session_token  UNIQUE (session_token),
    CONSTRAINT fk_session_user   FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
);

CREATE INDEX idx_sessions_user_id   ON user_sessions (user_id);
CREATE INDEX idx_sessions_expires   ON user_sessions (expires_at);

-- ── audit_log ─────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS audit_log (
    id           BIGSERIAL    NOT NULL,
    actor_id     UUID         NULL  COMMENT 'User who performed the action',
    actor_type   VARCHAR(20)  NOT NULL DEFAULT 'user' CONSTRAINT chk_actor_type CHECK (actor_type IN ('user','api_key','system','oauth_client')),
    action       VARCHAR(100) NOT NULL COMMENT 'e.g. user.login, alarm.acknowledge, report.create',
    resource_type VARCHAR(50) NULL,
    resource_id  TEXT         NULL,
    old_value    JSONB        NULL,
    new_value    JSONB        NULL,
    ip_address   INET         NULL,
    user_agent   TEXT         NULL,
    result       VARCHAR(20)  NOT NULL DEFAULT 'success' CONSTRAINT chk_result CHECK (result IN ('success','failure','partial')),
    error_message TEXT        NULL,
    created_at   TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT pk_audit_log PRIMARY KEY (id)
) PARTITION BY RANGE (created_at);

-- Create monthly partitions for current and next 3 months
CREATE TABLE audit_log_2024_01 PARTITION OF audit_log
    FOR VALUES FROM ('2024-01-01') TO ('2024-02-01');
CREATE TABLE audit_log_2024_02 PARTITION OF audit_log
    FOR VALUES FROM ('2024-02-01') TO ('2024-03-01');
CREATE TABLE audit_log_2024_03 PARTITION OF audit_log
    FOR VALUES FROM ('2024-03-01') TO ('2024-04-01');
CREATE TABLE audit_log_2024_04 PARTITION OF audit_log
    FOR VALUES FROM ('2024-04-01') TO ('2025-01-01');

CREATE INDEX idx_audit_actor_id    ON audit_log (actor_id, created_at);
CREATE INDEX idx_audit_action      ON audit_log (action, created_at);
CREATE INDEX idx_audit_resource    ON audit_log (resource_type, resource_id);

COMMENT ON TABLE audit_log IS 'Immutable audit trail for all portal actions. Partitioned by month.';
