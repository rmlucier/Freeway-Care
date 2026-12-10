-- Muse people list: admin only, names of adults in the care pool, copies recorded + audited. Run: ops/test-db.sh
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

insert into people (id, church_id, first_name, last_name, birthdate, care_confirmed_at) values
  ('00000000-0000-0000-0000-00000000f001', '00000000-0000-0000-0000-00000000c001', 'Kid', 'Muse', current_date - 3650, now()),
  ('00000000-0000-0000-0000-00000000f002', '00000000-0000-0000-0000-00000000c001', 'Adult', 'Muse', current_date - 15000, now()),
  ('00000000-0000-0000-0000-00000000f003', '00000000-0000-0000-0000-00000000c001', 'Gone', 'Muse', null, now());
update people set archived_at = now() where id = '00000000-0000-0000-0000-00000000f003';

select pg_temp.as_user(:elissa);
select pg_temp.fails('select * from muse_people()', 'non-admin cannot build the Muse list');
select pg_temp.fails('select muse_list_copied(''full'', ''{}'')', 'non-admin cannot record a copy');

select pg_temp.as_user(:roy);
select pg_temp.check(exists (select 1 from muse_people() where name = 'Adult Muse' and not already_sent), 'adult in pool listed');
select pg_temp.check(not exists (select 1 from muse_people() where name = 'Kid Muse'), 'under-18 never listed');
select pg_temp.check(not exists (select 1 from muse_people() where name = 'Gone Muse'), 'archived never listed');
select muse_list_copied('full', array(select person_id from muse_people()));
select pg_temp.check((select already_sent from muse_people() where name = 'Adult Muse'), 'copy marks people as sent');
select pg_temp.check(muse_list_last_copied() is not null, 'last copy time known');
select pg_temp.check(exists (select 1 from audit_log where table_name = 'muse_list_copies' and action = 'insert'), 'copy is audited');
rollback;
