-- Freeway Care · step 16a tests: Connectedness rings, vibe checks, overrides, movement. Run: ops/test-db.sh
\set ON_ERROR_STOP 1
begin;
create function pg_temp.as_user(uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true),
         set_config('role', 'authenticated', true)
$$;
create function pg_temp.check(ok bool, msg text) returns void language plpgsql as $$
begin
  if ok is not true then raise exception 'FAIL: %', msg; end if;
  raise notice 'ok  %', msg;
end $$;
create function pg_temp.fails(q text, msg text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then raise notice 'ok  %', msg; return; end;
  raise exception 'FAIL: % (no error)', msg;
end $$;
\set roy    '''00000000-0000-0000-0000-0000000000a1'''
\set elissa '''00000000-0000-0000-0000-0000000000a2'''
\set staff  '''00000000-0000-0000-0000-0000000000a3'''
\set dave   '''00000000-0000-0000-0000-000000000005'''
\set paula  '''00000000-0000-0000-0000-000000000002'''
\set mark   '''00000000-0000-0000-0000-000000000008'''

select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from connectedness_list()) > 0, 'rings computed on first read');
select pg_temp.check((select ring from connectedness_list() where person_id = :dave::uuid) = 'core', 'every Sunday + group + serving → Core');
select pg_temp.check((select ring from connectedness_list() where person_id = :mark::uuid) = 'fringe', '3 of 12 Sundays, no ties → Fringe');
select pg_temp.check((select ring from connectedness_list() where name like 'Gary%') = 'new', 'first 6 weeks → New');
select pg_temp.check((select count(*) from connectedness_list() where reasons = '{}') = 0, 'every ring has reasons');
select pg_temp.check((select care_band is not null from connectedness_list() where person_id = :dave::uuid), 'Care Level band rides along');
reset role;

-- vibe: own rows only; can move the ring by one at most
select pg_temp.as_user(:roy);
insert into vibe_checks (person_id, ring) values (:paula, 'core');
reset role;
select pg_temp.as_user(:elissa);
insert into vibe_checks (person_id, ring) values (:paula, 'core');
select pg_temp.check((select count(*) from vibe_checks) = 1, 'Elissa sees only her own vibe');
reset role;
select pg_temp.as_user(:staff);
insert into vibe_checks (person_id, ring) values (:mark, 'core'), (:paula, 'core');
select refresh_connectedness();
select pg_temp.check((select ring from connectedness_list() where person_id = :paula::uuid) = 'connected', 'vibe is one input, not a veto: no group keeps Paula Connected');
select pg_temp.check((select ring from connectedness_list() where person_id = :mark::uuid) = 'connected', 'vibe moves Fringe at most one ring');
select pg_temp.check((select bool_or(r like 'data says Fringe%') from connectedness_list(), unnest(reasons) r where person_id = :mark::uuid), 'disagreement surfaced');
select pg_temp.check((select bool_or(r = '1 staff say Core') from connectedness_list(), unnest(reasons) r where person_id = :mark::uuid), 'vibe count, not who');
select pg_temp.check((select disagree from connectedness_list() where person_id = :mark::uuid), 'two rings apart → disagreement');
select pg_temp.check(not exists (select 1 from vibe_queue(25) where person_id = :mark::uuid), 'already vibed → not in my queue');
select pg_temp.fails($$update connectedness set ring = 'core'$$, 'no direct writes');
select pg_temp.fails($$select override_ring('00000000-0000-0000-0000-000000000008', 'core', 'x')$$, 'staff cannot override');
reset role;

-- Claude never writes a vibe
select pg_temp.as_user(:roy);
select set_config('app.via', 'claude', true);
select pg_temp.fails($$insert into vibe_checks (person_id, ring) values ('00000000-0000-0000-0000-000000000008', 'fringe')$$, 'Claude cannot record a vibe');
select set_config('app.via', '', true);

-- override
select pg_temp.fails($$select override_ring('00000000-0000-0000-0000-000000000008', 'core', '')$$, 'override needs a reason');
select override_ring(:mark, 'core', 'leads the men''s breakfast informally');
select pg_temp.check((select ring = 'core' and overridden from connectedness_list() where person_id = :mark::uuid), 'override applies');
select override_ring(:mark, null, 'clear');
-- finer slider: 1-9 inside the rings
select set_ring_position(:mark, 4, 'stepping in');
select pg_temp.check((select ring = 'connected' and overridden from connectedness_list() where person_id = :mark::uuid), 'position 4 → Connected');
select pg_temp.check(ring_position(:mark) = 4, 'position is kept');
select set_ring_position(:mark, 9, 'leads');
select pg_temp.check((select ring from connectedness_list() where person_id = :mark::uuid) = 'core', 'position 9 → Core');
select pg_temp.fails($$select set_ring_position('00000000-0000-0000-0000-000000000008', 10, 'x')$$, 'position must be 1-9');
select override_ring(:mark, null, 'clear');
select pg_temp.check(ring_position(:mark) = (select case ring when 'fringe' then 2 when 'connected' then 5 when 'core' then 8 end from connectedness_list() where person_id = :mark::uuid), 'clearing returns to the middle of the computed ring');
reset role;
select pg_temp.check((select count(*) from audit_log where table_name = 'connectedness' and person_id = :mark::uuid
  and actor = :roy::uuid and action = 'update') >= 2, 'ring override + clear are audit-logged');
select pg_temp.check(not exists (select 1 from audit_log where table_name = 'connectedness' and person_id <> :mark::uuid),
  'computed ring refreshes are not audit-logged');

-- movement: pretend Dave was Fringe 40 days ago
insert into connectedness_history (person_id, church_id, ring, at) values (:dave, '00000000-0000-0000-0000-00000000c001', 'fringe', current_date - 40);
insert into connectedness_history (person_id, church_id, ring, at) values (:paula, '00000000-0000-0000-0000-00000000c001', 'core', current_date - 40);
select pg_temp.as_user(:roy);
select pg_temp.check((select direction from ring_movement(30) where person_id = :dave::uuid) = 'in', 'moved in');
reset role;
-- only the care pool: a PCO record with no recent signal isn't rated
update people set pco_id = 'pco-old-1', status = 'guest', needs_care = false, care_confirmed_at = null, first_visit_on = null
  where id = :mark;
delete from attendance where person_id = :mark; delete from contact_events where person_id = :mark; delete from group_members where person_id = :mark;
select pg_temp.as_user(:roy);
select pg_temp.check(not exists (select 1 from connectedness_list() where person_id = :mark::uuid), 'outside the care pool → no ring');
select pg_temp.check(not exists (select 1 from care_level_list() where person_id = :mark::uuid), 'outside the care pool → no Care Level');
reset role;
rollback;
