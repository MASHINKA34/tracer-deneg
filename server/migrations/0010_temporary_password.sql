ALTER TABLE users
  ADD COLUMN temp_password_expires_at timestamptz,
  ADD COLUMN must_change_password boolean NOT NULL DEFAULT false;
