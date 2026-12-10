-- Freeway Care · step 18a tests: My circle (private), care tasks, meal trains, volunteers. Run: ops/test-db.sh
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
\set paula  '''00000000-0000-0000-0000-000000000002'''
\set dave   '''00000000-0000-0000-0000-000000000005'''
\set dana   '''00000000-0000-0000-0000-000000000006'''
\set frank  '''00000000-0000-0000-0000-000000000011'''

-- My circle is private
select pg_temp.as_user(:roy);
insert into my_circle (name, relation, rhythm_days) values ('Jim (accountability)', 'accountability', 14);
insert into my_rhythms (label, every_days) values ('date night', 7);
select pg_temp.check(exists (select 1 from my_circle_today() where kind = 'nobody_asked'), 'no one asked in 30 days → prompt');
select pg_temp.check(exists (select 1 from my_circle_today() where kind = 'circle'), 'circle person due');
select pg_temp.check(exists (select 1 from my_circle_today() where kind = 'rhythm'), 'my rhythm due');
insert into asked_about_me default values;
update my_circle set last_contact_at = now(); update my_rhythms set last_done_on = current_date;
select pg_temp.check((select count(*) from my_circle_today()) = 0, 'all caught up → no cards');
reset role;
select pg_temp.as_user(:elissa);
select pg_temp.check((select count(*) from my_circle) = 0, 'Elissa can''t see Roy''s circle');
select pg_temp.check((select count(*) from my_circle_today()) = 0, 'nor his cards');
reset role;

-- care tasks + volunteers
update people set care_volunteer = true, volunteer_skills = '{meals}' where id in (:dave, :dana);
update people set care_volunteer = true where id = :paula;   -- Pete's household: not asked to cook for her own family
select pg_temp.as_user(:roy);
insert into care_tasks (id, person_id, kind, title, details) values
  ('00000000-0000-0000-0000-0000000c7001', :pete, 'meal_train', 'Meals for the Practices after surgery', 'no nuts; drop off at 5');
insert into care_task_slots (task_id, slot_date) values
  ('00000000-0000-0000-0000-0000000c7001', current_date + 1), ('00000000-0000-0000-0000-0000000c7001', current_date + 3);
select pg_temp.check((select count(*) from suggest_volunteers('00000000-0000-0000-0000-0000000c7001')) = 2, 'two willing volunteers');
select pg_temp.check(not exists (select 1 from suggest_volunteers('00000000-0000-0000-0000-0000000c7001') where person_id = :paula::uuid), 'family isn''t asked to help themselves');
update care_task_slots set volunteer_id = :dave, status = 'asked' where slot_date = current_date + 1;
select pg_temp.check((select asked_at is not null from care_task_slots where volunteer_id = :dave::uuid), 'asked time recorded');
select pg_temp.check(not exists (select 1 from suggest_volunteers('00000000-0000-0000-0000-0000000c7001') where person_id = :dave::uuid), 'not asked twice for one task');
update care_task_slots set status = 'yes' where volunteer_id = :dave;
select pg_temp.check(exists (select 1 from care_task_reminders() where volunteer_id = :dave::uuid), 'remind Dave tomorrow');
update care_task_slots set volunteer_id = :dana, status = 'yes' where slot_date = current_date + 3;
select pg_temp.check((select status from care_tasks where id = '00000000-0000-0000-0000-0000000c7001') = 'filled', 'all slots yes → filled');
update care_task_slots set status = 'done';
select pg_temp.check((select status = 'done' and done_on = current_date from care_tasks where id = '00000000-0000-0000-0000-0000000c7001'), 'all done → done');
reset role;
select pg_temp.as_user(:staff);
select pg_temp.check((select count(*) from care_tasks) = 0, 'staff don''t see care tasks');
reset role;
rollback;
