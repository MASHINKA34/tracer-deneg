CREATE TABLE feedback (
  id uuid PRIMARY KEY,
  user_id uuid REFERENCES users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  text text NOT NULL CHECK (octet_length(text) BETWEEN 1 AND 65536),
  logs text CHECK (octet_length(logs) <= 204800),
  app_version text NOT NULL,
  android_sdk integer,
  device_model text,
  status text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'closed')),
  admin_note text,
  closed_at timestamptz
);

CREATE INDEX feedback_created_at ON feedback (created_at);

CREATE TABLE feedback_images (
  feedback_id uuid NOT NULL REFERENCES feedback (id) ON DELETE CASCADE,
  position smallint NOT NULL CHECK (position BETWEEN 0 AND 2),
  bytes bytea NOT NULL CHECK (octet_length(bytes) BETWEEN 1 AND 409600),
  PRIMARY KEY (feedback_id, position)
);
