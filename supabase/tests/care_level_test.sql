-- Freeway Care · step 16 tests: Care Level, overrides, mentorships. Run: ops/test-db.sh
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
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set frank  '''00000000-0000-0000-0000-000000000011'''
\set rita   '''00000000-0000-0000-0000-000000000014'''

select pg_temp.as_user(:roy);
select pg_temp.check(refresh_care_levels() > 0, 'refresh computes levels');
select pg_temp.check((select count(*) from care_level_list() where reasons = '{}') = 0, 'every level has reasons');
select pg_temp.check((select band from care_level_list() where name like 'Gary%') = 'new', 'new guest → band new, no number');
reset role;

-- needs_care forces level 1
update people set needs_care = true where id = :pete;
select pg_temp.as_user(:roy);
select refresh_care_levels();
select pg_temp.check((select level from care_level_list() where person_id = :pete::uuid) = 1, 'needs care → level 1');
reset role;
update people set needs_care = false where id = :pete;

-- hard life event with no conversation since → −2, plain reason
insert into life_events (church_id, person_id, event_type, event_date, author_pastor)
  select church_id, id, 'hospital', current_date - 3, :roy from people where id = :frank;
select pg_temp.as_user(:roy);
select refresh_care_levels();
select pg_temp.check((select bool_or(r like 'recent hospital%') from care_level_list(), unnest(reasons) r where person_id = :frank::uuid), 'hospital → reason');
reset role;

-- overrides: pastors only, reason required, expiry
select pg_temp.as_user(:staff);
select pg_temp.check((select count(*) from care_level_list()) > 0, 'staff can read levels');
select pg_temp.fails($$select override_care_level('00000000-0000-0000-0000-000000000014', 2, 'x')$$, 'staff cannot override');
reset role;
select pg_temp.as_user(:roy);
select pg_temp.fails($$select override_care_level('00000000-0000-0000-0000-000000000014', 2, ' ')$$, 'override needs a reason');
select override_care_level(:rita, 2, 'marriage strain; Roy knows');
select pg_temp.check((select level = 2 and overridden and band = 'care_now' from care_level_list() where person_id = :rita::uuid), 'override applies');
select pg_temp.check((select count(*) from care_level_list('care_now') where person_id = :rita::uuid) = 1, 'band filter uses override');
select override_care_level(:rita, null, 'cleared');
select pg_temp.check((select not overridden from care_level_list() where person_id = :rita::uuid), 'null clears override');
reset role;
select pg_temp.check((select count(*) from audit_log where table_name = 'care_levels' and person_id = :rita::uuid
  and action = 'update') = 2, 'Care Level override + clear are audit-logged');

-- no direct writes
select pg_temp.as_user(:roy);
select pg_temp.fails($$update care_levels set level = 10$$, 'no direct writes to care_levels');
reset role;

-- mentorships
select pg_temp.as_user(:roy);
insert into mentorships (mentor_id, mentee_id, kind, status) values (:pete, :frank, 'paul_timothy', 'active');
select pg_temp.check((select church_id from mentorships where mentee_id = :frank::uuid) = '00000000-0000-0000-0000-00000000c001', 'church set from people');
select pg_temp.fails($$insert into mentorships (mentor_id, mentee_id, kind) values ('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000011','paul_timothy')$$, 'one live pairing per kind');
select refresh_care_levels();
select pg_temp.check((select 'has a Paul' = any(reasons) from care_level_list() where person_id = :frank::uuid), 'Timothy gets "has a Paul"');
select pg_temp.check((select 'mentoring someone' = any(reasons) from care_level_list() where person_id = :pete::uuid), 'Paul gets "mentoring someone"');
reset role;
select pg_temp.as_user(:staff);
select pg_temp.fails($$insert into mentorships (mentor_id, mentee_id, kind) values ('00000000-0000-0000-0000-000000000014','00000000-0000-0000-0000-000000000011','barnabas')$$, 'staff cannot start mentorships');
reset role;

-- history row per day
select pg_temp.check((select count(*) from care_level_history where at = current_date) > 0, 'history kept');
rollback;
