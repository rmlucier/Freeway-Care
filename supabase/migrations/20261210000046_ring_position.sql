-- Finer Connectedness slider (Roy): 1–9 inside the three rings. 1–3 Fringe, 4–6 Connected, 7–9 Core.
-- The ring stays the rating (§8c); the position is just where in the ring the pastor's override sits.
alter table public.connectedness add column override_position int check (override_position between 1 and 9);

create or replace function public.ring_zone(p int) returns text language sql immutable as $$
  select case when p <= 3 then 'fringe' when p <= 6 then 'connected' else 'core' end
$$;

-- Where the slider sits: the pinned position while an override is active, else the middle of the computed ring.
-- null = 'new' (first 6 weeks, not placed yet).
create or replace function public.ring_position(p_person uuid) returns int
language sql stable security definer set search_path = public as $$
  select case
    when c.override_until >= current_date and c.override_ring is not null
      then coalesce(c.override_position, case c.override_ring when 'fringe' then 2 when 'connected' then 5 else 8 end)
    when c.ring = 'fringe' then 2 when c.ring = 'connected' then 5 when c.ring = 'core' then 8
  end
  from connectedness c
  where c.person_id = p_person and c.church_id = my_church_id() and is_pastor_or_staff()
$$;

-- Pin by position; sets the ring from the zone. Same rules as override_ring (pastors only, reason required, audited).
create or replace function public.set_ring_position(p_person uuid, p_position int, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_position is null or p_position < 1 or p_position > 9 then
    raise exception 'position 1-9' using errcode = 'check_violation'; end if;
  perform override_ring(p_person, ring_zone(p_position), p_reason);
  update connectedness set override_position = p_position where person_id = p_person and church_id = my_church_id();
end $$;

-- Clearing the ring override clears the position too.
create or replace function public.clear_ring_position() returns trigger language plpgsql as $$
begin
  if new.override_ring is null then new.override_position := null; end if;
  return new;
end $$;
create trigger connectedness_clear_position before update on public.connectedness
  for each row execute function public.clear_ring_position();

revoke execute on function public.ring_position(uuid), public.set_ring_position(uuid, int, text) from public, anon;
grant execute on function public.ring_position(uuid), public.set_ring_position(uuid, int, text), public.ring_zone(int) to authenticated;
