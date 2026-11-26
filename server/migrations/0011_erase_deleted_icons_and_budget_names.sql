UPDATE categories
SET icon = NULL
WHERE deleted_at IS NOT NULL
  AND icon IS NOT NULL;

ALTER TABLE budgets DISABLE TRIGGER budgets_seq;

UPDATE budgets
SET name = 'Удалённый бюджет', emoji = '📦'
WHERE deleted_at IS NOT NULL
  AND (name <> 'Удалённый бюджет' OR emoji <> '📦');

ALTER TABLE budgets ENABLE TRIGGER budgets_seq;
