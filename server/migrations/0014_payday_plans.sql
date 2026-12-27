CREATE TABLE payday_plans (
  budget_id uuid PRIMARY KEY REFERENCES budgets (id) ON DELETE CASCADE,
  amount_kopecks bigint,
  start_on date,
  payday date,
  updated_at timestamptz NOT NULL,
  updated_by uuid NOT NULL REFERENCES users (id) ON DELETE NO ACTION,
  seq bigint NOT NULL,
  CONSTRAINT payday_plans_period_check CHECK (
    (amount_kopecks IS NULL AND start_on IS NULL AND payday IS NULL)
    OR (
      amount_kopecks IS NOT NULL AND amount_kopecks BETWEEN 1 AND 1000000000
      AND start_on IS NOT NULL AND payday IS NOT NULL
      AND payday - start_on BETWEEN 1 AND 366
    )
  )
);

CREATE TRIGGER payday_plans_seq
  BEFORE INSERT OR UPDATE ON payday_plans
  FOR EACH ROW EXECUTE FUNCTION assign_change_seq();
