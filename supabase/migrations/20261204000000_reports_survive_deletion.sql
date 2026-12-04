-- Reports must never block deleting an account or a squad. The rule
-- "a report names a person or a squad" clashed with both being
-- ON DELETE SET NULL, so deleting a reported person (or the last member
-- leaving a reported squad) failed. public.report() already enforces
-- the rule when a report is made.
alter table public.reports drop constraint if exists reports_check;
