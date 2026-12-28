CREATE TABLE finance_entries (
  id uuid NOT NULL,
  budget_id uuid NOT NULL REFERENCES budgets (id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (
    kind IN ('limit', 'goal', 'account', 'income', 'transfer', 'refund', 'assignment')
  ),
  amount_kopecks bigint NOT NULL CHECK (amount_kopecks BETWEEN 0 AND 1000000000),
  saved_kopecks bigint NOT NULL DEFAULT 0 CHECK (saved_kopecks BETWEEN 0 AND amount_kopecks),
  title text NOT NULL DEFAULT '',
  account_id uuid,
  target_account_id uuid,
  expense_id uuid,
  category_id uuid,
  occurred_on date,
  updated_at timestamptz NOT NULL,
  updated_by uuid NOT NULL REFERENCES users (id) ON DELETE NO ACTION,
  deleted_at timestamptz,
  detached boolean NOT NULL DEFAULT false,
  seq bigint NOT NULL,
  PRIMARY KEY (id, budget_id),
  CHECK (NOT detached OR (
    kind = 'assignment' AND account_id IS NULL AND amount_kopecks = 0
    AND expense_id = id AND deleted_at IS NULL
  )),
  CHECK (kind <> 'goal' OR id = budget_id),
  CHECK (kind = 'goal' OR saved_kopecks = 0),
  CHECK (kind <> 'limit' OR deleted_at IS NOT NULL OR id IS NOT DISTINCT FROM category_id),
  CHECK (kind <> 'assignment' OR deleted_at IS NOT NULL OR id IS NOT DISTINCT FROM expense_id)
);

-- При переносе траты прежнему бюджету остаётся только отметка снятия счёта.
-- Все действующие записи и надгробия сохраняют глобальную уникальность id.
CREATE UNIQUE INDEX finance_entries_id ON finance_entries (id) WHERE NOT detached;
CREATE INDEX finance_entries_budget_seq ON finance_entries (budget_id, seq);
CREATE INDEX finance_entries_expense ON finance_entries (expense_id)
  WHERE expense_id IS NOT NULL AND deleted_at IS NULL;
CREATE INDEX finance_entries_account ON finance_entries (account_id)
  WHERE account_id IS NOT NULL AND deleted_at IS NULL;
CREATE INDEX finance_entries_target ON finance_entries (target_account_id)
  WHERE target_account_id IS NOT NULL AND deleted_at IS NULL;

CREATE TRIGGER finance_entries_seq
  BEFORE INSERT OR UPDATE ON finance_entries
  FOR EACH ROW EXECUTE FUNCTION assign_change_seq();
