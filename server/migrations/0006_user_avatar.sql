ALTER TABLE users
  ADD COLUMN avatar text CHECK (octet_length(avatar) <= 49152);

CREATE OR REPLACE TRIGGER users_seq_profile
  BEFORE UPDATE ON users
  FOR EACH ROW
  WHEN (
    OLD.display_name IS DISTINCT FROM NEW.display_name
    OR OLD.birthday_month IS DISTINCT FROM NEW.birthday_month
    OR OLD.birthday_day IS DISTINCT FROM NEW.birthday_day
    OR OLD.deleted_at IS DISTINCT FROM NEW.deleted_at
    OR OLD.avatar IS DISTINCT FROM NEW.avatar
  )
  EXECUTE FUNCTION assign_change_seq();
