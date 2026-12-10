-- Freeway Care · step 23 tests: orientation, invites, leader role. Run: ops/test-db.sh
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
\set lee    '''00000000-0000-0000-0000-0000000000a7'''
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set paula  '''00000000-0000-0000-0000-000000000002'''

-- ── Orientation ──────────────────────────────────────────────────────────────
-- (the migration marks existing admins done; the seed runs after it, so do the same here)
insert into orientation_progress (pastor_id, church_id, step, practice_mode, completed_at)
values (:roy, '00000000-0000-0000-0000-00000000c001', 17, false, now());
select pg_temp.as_user(:roy);
select pg_temp.check((orientation_state()->>'done')::bool, 'existing admin has already been through orientation');
select pg_temp.as_user(:elissa);
select pg_temp.check((orientation_state()->>'step')::int = 1 and (orientation_state()->>'practice_mode')::bool,
  'Elissa starts at step 1 in practice mode');
select pg_temp.fails('select set_orientation_step(5)', 'no skipping ahead');
select set_orientation_step(2);
select set_orientation_step(3);
select pg_temp.check((my_orientation()).step = 3, 'progress is saved');
select pg_temp.fails('select finish_orientation()', 'cannot finish before step 16');
do $$ begin for i in 4..16 loop perform set_orientation_step(i); end loop; end $$;
select finish_orientation();
select pg_temp.check(not (orientation_state()->>'practice_mode')::bool, 'practice mode turns off at the end');
select pg_temp.check((orientation_state()->>'day1_tip')::bool, 'Day 1 tip is due');
select orientation_tip_seen();
select pg_temp.check(not (orientation_state()->>'day1_tip')::bool, 'Day 1 tip shows once');
select pg_temp.check(not (orientation_state()->>'day7_check')::bool, 'Day 7 check waits a week');
select pg_temp.check(orientation_day7('too_many') = 2, 'too many → one fewer a day');
select pg_temp.check(orientation_day7('too_few') = 2, 'Day 7 check answers once');
select replay_orientation(10);
select pg_temp.check((my_orientation()).step = 10 and (my_orientation()).practice_mode, 'walk me through it again: practice mode back on');
select pg_temp.fails('select * from orientation_overview()', 'only admin sees everyone''s progress');
select pg_temp.as_user(:roy);
select pg_temp.check((select step from orientation_overview() where pastor_id = :elissa) = 10, 'admin sees the step');
select pg_temp.check((select count(*) from orientation_progress where pastor_id <> :roy) = 0, 'admin cannot read other rows directly');

-- ── Invites ──────────────────────────────────────────────────────────────────
reset role;
select pg_temp.fails($$select begin_invite('00000000-0000-0000-0000-0000000000a2', 'x@example.test', 'X', null, 'm', 'pastor')$$,
  'only an admin can invite');
select pg_temp.fails($$select begin_invite('00000000-0000-0000-0000-0000000000a1', 'not-an-email', 'X', null, 'm', 'pastor')$$,
  'email is checked');
select pg_temp.fails($$select begin_invite('00000000-0000-0000-0000-0000000000a1', 'x@example.test', 'X', null, 'm', 'admin')$$,
  'cannot invite another admin');
insert into auth.users (id, instance_id, aud, role, email) values
  (:lee, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'lee@example.test');
select finish_invite(begin_invite(:roy, 'Lee@Example.test', 'Lee Leader', '+15550000007', 'm', 'leader'), :lee);
select pg_temp.check((select role from pastors where id = :lee) = 'leader', 'invite makes the pastors row');
select pg_temp.check((select step from orientation_progress where pastor_id = :lee) = 1, 'invitee starts orientation');
select pg_temp.as_user(:elissa);
select pg_temp.fails($$select finish_invite(gen_random_uuid(), gen_random_uuid())$$, 'app users cannot call invite functions');

-- ── Leaders ──────────────────────────────────────────────────────────────────
select pg_temp.as_user(:lee);
select pg_temp.check(not exists (select 1 from leader_my_people()), 'a new leader has nobody');
select pg_temp.check((select count(*) from people) = 0, 'leaders cannot read the people table');
select pg_temp.check((select count(*) from contact_events) = 0, 'leaders cannot read the contact log');
select pg_temp.fails('select assign_to_leader(auth.uid(), ''00000000-0000-0000-0000-000000000001'')', 'leaders cannot assign themselves');
select pg_temp.as_user(:roy);
select assign_to_leader(:lee, :pete);
select pg_temp.fails('select assign_to_leader(''00000000-0000-0000-0000-0000000000a2'', ''00000000-0000-0000-0000-000000000002'')',
  'only leaders can be assigned people');
select pg_temp.as_user(:lee);
select pg_temp.check((select count(*) from leader_my_people()) = 1, 'leader sees their assigned person');
select pg_temp.check((leader_person(:pete)->>'name') like 'Pete%', 'leader sees basics');
select pg_temp.check(not (leader_person(:pete) ? 'ring'), 'leaders never see rings');
select pg_temp.fails('select leader_person(''00000000-0000-0000-0000-000000000002'')', 'not Paula, who is not assigned');
select leader_log_contact(:pete, 'call');
select pg_temp.fails('select leader_log_contact(''00000000-0000-0000-0000-000000000002'')', 'cannot log contact for others');
select pg_temp.check(jsonb_array_length(leader_person(:pete)->'my_contacts') = 1, 'own contact log');
select pg_temp.as_user(:roy);
insert into contact_events (church_id, person_id, pastor_id, channel, direction, source)
values ('00000000-0000-0000-0000-00000000c001', :pete, :roy, 'sms', 'out', 'manual');
select pg_temp.as_user(:lee);
select pg_temp.check(jsonb_array_length(leader_person(:pete)->'my_contacts') = 1, 'own contacts only, not Roy''s');
select leader_finish_promise(leader_add_promise(:pete, 'Bring the book'), 'done');
select pg_temp.check(jsonb_array_length(leader_person(:pete)->'my_promises') = 0, 'promise done');
select pg_temp.check((select count(*) from read_prayer_requests(:pete)) = 0, 'no prayer unless shared with them');
reset role;
insert into prayer_requests (church_id, person_id, author_pastor, request, shared_with)
values ('00000000-0000-0000-0000-00000000c001', :pete, :roy, 'Shared with Lee', array[:lee]::uuid[]);
select pg_temp.as_user(:lee);
select pg_temp.check((select count(*) from read_prayer_requests(:pete)) = 1, 'prayer shared with the leader is readable');
select pg_temp.as_user(:roy);
select pg_temp.check(exists (select 1 from contact_events where pastor_id = :lee), 'pastors see the leader''s contact log');

rollback;
