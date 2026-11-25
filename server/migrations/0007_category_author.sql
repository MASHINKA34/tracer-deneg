ALTER TABLE categories
  ADD COLUMN author_id uuid REFERENCES users (id) ON DELETE NO ACTION;
