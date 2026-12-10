-- Freeway Care · step 17 tests: events, invites, follow-ups. Run: ops/test-db.sh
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
\set mark   '''00000000-0000-0000-0000-000000000008'''
\set frank  '''00000000-0000-0000-0000-000000000011'''
\set gary   '''00000000-0000-0000-0000-000000000004'''

select pg_temp.as_user(:roy);
insert into church_events (id, source, source_id, title, starts_at, audience, kind) values
  ('00000000-0000-0000-0000-0000000e0001', 'manual', 'b1', 'Men''s Breakfast', now() + interval '5 days', '{men}', 'social'),
  ('00000000-0000-0000-0000-0000000e0002', 'manual', 'c1', 'Leadership Class', now() + interval '6 days', '{everyone}', 'class'),
  ('00000000-0000-0000-0000-0000000e0003', 'manual', 'p1', 'Picnic', now() - interval '1 day', '{everyone}', 'social'),
  ('00000000-0000-0000-0000-0000000e0004', 'manual', 'w1', 'Women''s Night', now() - interval '3 days', '{women}', 'social');
select pg_temp.check((select bool_and(p.gender = 'm') from who_should_i_invite('00000000-0000-0000-0000-0000000e0001') w join people p on p.id = w.person_id), 'men''s breakfast → men only');
update people set needs_care = true where id = :dave;
select pg_temp.check(not exists (select 1 from who_should_i_invite('00000000-0000-0000-0000-0000000e0002', 80) where person_id = :dave::uuid), 'needs care → never invited to an event');
update people set needs_care = false where id = :dave;
insert into event_registrations (event_id, person_id, status) values ('00000000-0000-0000-0000-0000000e0001', :pete, 'registered');
select pg_temp.check(not exists (select 1 from who_should_i_invite('00000000-0000-0000-0000-0000000e0001') where person_id = :pete::uuid), 'registered → skipped');
insert into event_invites (event_id, person_id, via) values ('00000000-0000-0000-0000-0000000e0002', :mark, 'pick');
select pg_temp.check(not exists (select 1 from who_should_i_invite('00000000-0000-0000-0000-0000000e0001') where person_id = :mark::uuid), 'one event mention per week');
select pg_temp.check(not exists (select 1 from event_angle(:mark)), 'no angle after this week''s mention');
select pg_temp.check(not exists (select 1 from who_should_i_invite('00000000-0000-0000-0000-0000000e0002', 80) where person_id = :gary::uuid), 'new guest: no class invite');
update people set next_step = 'take the leadership class' where id = :frank;
select pg_temp.check((select person_id from who_should_i_invite('00000000-0000-0000-0000-0000000e0002', 80) limit 1) = :frank::uuid, 'next-step match comes first');
select pg_temp.check((select title from event_angle(:frank)) = 'Leadership Class', 'event angle for a pick');

-- follow-ups
insert into event_registrations (event_id, person_id, status) values ('00000000-0000-0000-0000-0000000e0003', :frank, 'attended');
select pg_temp.check(exists (select 1 from event_followups() where person_id = :frank::uuid and kind = 'how_was_it'), 'attended → how was it');
insert into contact_events (person_id, pastor_id, channel, direction, source) values (:frank, :roy, 'sms', 'out', 'tap_to_text');
select pg_temp.check(not exists (select 1 from event_followups() where person_id = :frank::uuid), 'talked since → no follow-up');
reset role;

-- permissions
select pg_temp.as_user(:staff);
select pg_temp.fails($$insert into church_events (source, source_id, title, starts_at) values ('manual','x','X', now())$$, 'staff cannot add events');
select pg_temp.check((select count(*) from church_events) = 4, 'staff can read events');
select pg_temp.check(not exists (select 1 from who_should_i_invite('00000000-0000-0000-0000-0000000e0001')), 'staff get no invite lists');
insert into event_registrations (event_id, person_id, status) values ('00000000-0000-0000-0000-0000000e0001', :dave, 'attended');
select pg_temp.check(true, 'staff can mark attendance at events');
reset role;
select pg_temp.as_user(:elissa);
update church_events set invite_priority = 3;
reset role;
select pg_temp.check((select max(invite_priority) from church_events) = 0, 'only the admin boosts events');
select pg_temp.as_user(:elissa);
reset role;
rollback;
