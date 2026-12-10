-- Profile sliders (PersonScreen): a pastor's quick Care Level / ring override is now audit-logged.
-- Only changes to the override itself are logged, so the lazy refresh of computed values doesn't flood audit_log.
create trigger care_levels_override_audit
  after update of override_level, override_reason on public.care_levels
  for each row when (old.override_level is distinct from new.override_level or old.override_reason is distinct from new.override_reason)
  execute function public.audit_row();

create trigger connectedness_override_audit
  after update of override_ring, override_reason on public.connectedness
  for each row when (old.override_ring is distinct from new.override_ring or old.override_reason is distinct from new.override_reason)
  execute function public.audit_row();
