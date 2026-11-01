ALTER TABLE categories
  ADD COLUMN is_preset boolean NOT NULL DEFAULT false,
  ADD COLUMN color_hex text CHECK (color_hex ~ '^#[0-9A-F]{6}$'),
  ADD COLUMN icon text CHECK (octet_length(icon) <= 49152);

UPDATE categories
SET is_preset = true
WHERE deleted_at IS NULL
  AND NOT is_system
  AND (name, emoji) IN (VALUES
    ('Продукты', '🛒'),
    ('Кафе', '☕'),
    ('Транспорт', '🚇'),
    ('Дом', '🏠'),
    ('Здоровье', '💊'),
    ('Спорт', '🏋️'),
    ('Развлечения', '🎮'),
    ('Одежда', '👕'),
    ('Связь', '📱'),
    ('Подарки', '🎁')
  );
