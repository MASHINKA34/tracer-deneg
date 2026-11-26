CREATE TABLE user_consents (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  document text NOT NULL CHECK (document IN ('pd')),
  version text NOT NULL CHECK (version ~ '^[1-9][0-9]{0,8}$'),
  accepted_at timestamptz NOT NULL DEFAULT now(),
  app_version text CHECK (octet_length(app_version) <= 100),
  UNIQUE (user_id, document, version)
);
