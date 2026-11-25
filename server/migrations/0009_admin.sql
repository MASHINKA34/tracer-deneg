CREATE TABLE admin_sessions (
  id_hash text PRIMARY KEY CHECK (id_hash ~ '^[0-9a-f]{64}$'),
  config_tag text NOT NULL CHECK (config_tag ~ '^[0-9a-f]{32}$'),
  created_at timestamptz NOT NULL,
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  totp_step bigint NOT NULL,
  CHECK (expires_at > created_at)
);

CREATE INDEX admin_sessions_expires_at ON admin_sessions (expires_at);

CREATE TABLE admin_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at timestamptz NOT NULL,
  action text NOT NULL CHECK (action ~ '^[a-z_]{1,40}$'),
  object_id text CHECK (octet_length(object_id) BETWEEN 1 AND 64),
  ip text NOT NULL CHECK (octet_length(ip) BETWEEN 1 AND 64),
  outcome text NOT NULL CHECK (outcome ~ '^[a-z_]{1,40}$')
);

CREATE INDEX admin_log_at ON admin_log (at);
