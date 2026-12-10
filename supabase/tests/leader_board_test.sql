-- Freeway Care · step 18d tests: leader care, board snapshot. Run: ops/test-db.sh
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
\set frank  '''00000000-0000-0000-0000-000000000011'''

update groups set leader_person_id = :dave where id = '00000000-0000-0000-0000-0000000000e1';

-- Leader care
select pg_temp.as_user(:roy);
select pg_temp.check((select roles @> array['leads Tuesday men''s group','serves on Parking team'] from leader_care() where person_id = :dave),
  'Dave leads a group and serves on a team');
select pg_temp.check(not exists (select 1 from leader_care() where person_id = :frank), 'just serving on a team is not a leader');
select pg_temp.check((select signals @> array['Carrying 2 roles'] from leader_care() where person_id = :dave), 'two roles is a signal');
select pg_temp.check((select exists (select 1 from unnest(signals) s where s like 'Here and serving every Sunday%') from leader_care() where person_id = :dave),
  'serving every Sunday for 8+ weeks is a signal');
select pg_temp.check((select opener not ilike '%group%' and opener not ilike '%team%' from leader_care() where person_id = :dave),
  'opener is about them, not their ministry');
select pg_temp.check((select count(*) from leader_checkins() where person_id = :dave) = 1, 'Dave is due a leader check-in (Roy''s person)');
insert into contact_events (person_id, pastor_id, channel, direction, source) values (:dave, :roy, 'sms', 'out', 'manual');
select pg_temp.check((select count(*) from leader_checkins() where person_id = :dave) = 0, 'a recent check-in clears it');
select pg_temp.as_user(:staff);
select pg_temp.check((select count(*) from leader_care()) = 0, 'staff never see leader burnout signals');

-- Board snapshot
select pg_temp.as_user(:elissa);
select pg_temp.fails($q$select board_snapshot()$q$, 'only the admin makes the board snapshot');
select pg_temp.as_user(:roy);
select pg_temp.check((select board_snapshot(current_date) ? 'people_with_a_paul'), 'snapshot has the counts');
select pg_temp.check((select board_snapshot(current_date)::text !~ '(Pete|Paula|Dave|Dana|Frank|Tina|Mark|Sally|Rita|Gary|Wendy|Ollie)'),
  'snapshot has no names');
select pg_temp.check((select (board_snapshot(current_date)->>'real_conversations')::int >= 1), 'conversations this month are counted');
select pg_temp.check((select count(*) from board_snapshots) = 1, 'snapshot stored once per month');
reset role;
insert into board_snapshots (church_id, month, data)
values ('00000000-0000-0000-0000-00000000c001', (date_trunc('month', current_date) - interval '1 month')::date, '{"out_of_reach": 0}');
select pg_temp.as_user(:roy);
select pg_temp.check((select board_snapshot(current_date)->>'out_of_reach_change' is not null), 'change from last month is shown');
select pg_temp.as_user(:elissa);
select pg_temp.check((select count(*) from board_snapshots) = 0, 'stored snapshots are admin-only');

rollback;
