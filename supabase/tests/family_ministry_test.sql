-- Freeway Care · step 18c tests: family ministry mode (kids/youth pastors). Run: ops/test-db.sh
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
\set kara   '''00000000-0000-0000-0000-0000000000a5'''
\set yuri   '''00000000-0000-0000-0000-0000000000a6'''
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set paula  '''00000000-0000-0000-0000-000000000002'''
\set parker '''00000000-0000-0000-0000-000000000003'''
\set penny  '''00000000-0000-0000-0000-000000000004'''
\set dave   '''00000000-0000-0000-0000-000000000005'''
\set practice '''00000000-0000-0000-0000-0000000000d1'''
\set demo   '''00000000-0000-0000-0000-0000000000d2'''

insert into auth.users (id, instance_id, aud, role, email) values
  (:kara, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'kids@example.test'),
  (:yuri, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'youth@example.test');
insert into pastors (id, church_id, name, role) values
  (:kara, '00000000-0000-0000-0000-00000000c001', 'Kara Kids', 'children_pastor'),
  (:yuri, '00000000-0000-0000-0000-00000000c001', 'Yuri Youth', 'youth_pastor');

-- Scope
select pg_temp.as_user(:kara);
select pg_temp.check((select count(*) from people) = 0, 'kids pastor has no direct access to people');
select pg_temp.check((select count(*) from households) = 0, 'kids pastor has no direct access to households');
select pg_temp.check((select count(*) from my_families()) = 1, 'kids pastor sees one family (Practice)');
select pg_temp.check((select kids::text like '%Penny%' and kids::text not like '%Parker%' from my_families()), 'children: Penny (10), not Parker (16)');
select pg_temp.check((select parents::text like '%Pete%' and parents::text like '%Paula%' and parents::text not like '%Parker%' from my_families()),
  'parents are the adults; a 16-year-old is not a parent');
select pg_temp.check((select count(*) from my_families() where household_id = :demo) = 0, 'family without kids in range is hidden');
select pg_temp.check(not fam_is_my_parent(:dave), 'Dave is not one of my parents');
select pg_temp.as_user(:yuri);
select pg_temp.check((select kids::text like '%Parker%' and kids::text not like '%Penny%' from my_families()), 'youth: Parker, not Penny');
select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from my_families()) = 0, 'family tools return nothing for other roles');

-- Rhythm chosen at setup
select pg_temp.as_user(:kara);
select pg_temp.check((select not chosen and rhythm_days = 14 from fam_settings()), 'default rhythm 14 days until chosen');
select set_family_settings(7);
select pg_temp.check((select chosen and rhythm_days = 7 from fam_settings()), 'rhythm chosen: weekly');
select pg_temp.check((select count(*) from today_families()) = 1, 'never-contacted family is on Today');
select pg_temp.check((select reason is not null and opener is not null from today_families()), 'reason line explains why');

-- Parent cue: lesson → batch → drafts to parents only
select pg_temp.check((select count(*) from create_parent_cue(current_date, 'Daniel and the lions', 'God is with us when we are brave', 'When did you need to be brave this week?')) = 1,
  'parent cue lists the family to write for');
select pg_temp.check((select parent_name from create_parent_cue(current_date, 'Daniel and the lions', 'God is with us', 'When were you brave?')) is not null,
  're-running the cue reuses the week');
select pg_temp.check((select count(*) from parent_cues) = 1 and (select count(*) from batches) = 1, 'one cue, one batch for the week');
insert into drafts (batch_id, person_id, body) select batch_id, :pete, 'Hey Pete, ask Penny at dinner when she was brave this week.' from parent_cues;
select pg_temp.fails($q$insert into drafts (batch_id, person_id, body) select batch_id, '00000000-0000-0000-0000-000000000005', 'Hi Dave' from parent_cues$q$,
  'a cue draft to someone outside my families is refused');
select pg_temp.fails($q$insert into drafts (batch_id, person_id, body) select batch_id, '00000000-0000-0000-0000-000000000004', 'Hi Penny' from parent_cues$q$,
  'no direct texts to children');
select set_config('app.via', 'claude', true);
select pg_temp.fails($q$update batches set status = 'sending'$q$, 'Claude can''t send a parent cue');
select set_config('app.via', '', true);
select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from batches where name like 'Parent cue%') = 1, 'admin still sees every batch');
insert into batches (name) values ('Roy only');
select pg_temp.as_user(:kara);
select pg_temp.check((select count(*) from batches) = 1, 'kids pastor sees only their own batches');

-- Contacts
select log_family_contact(:pete, 'sms');
select pg_temp.fails($q$select log_family_contact('00000000-0000-0000-0000-000000000005')$q$, 'can''t log contact outside my families');
select pg_temp.check((select count(*) from today_families()) = 0, 'contacted family drops off Today');
select pg_temp.check((select last_contact is not null from my_families()), 'last contact shows on the family');

-- Child notes: private, audited, shareable
insert into child_notes (person_id, kind, body) values (:penny, 'working_on', 'Memory verse: Joshua 1:9');
select pg_temp.fails($q$insert into child_notes (person_id, body) values ('00000000-0000-0000-0000-000000000005', 'x')$q$, 'no notes on people outside my kids');
select pg_temp.fails($q$select body from child_notes$q$, 'child note bodies are not directly selectable');
select pg_temp.check((select count(*) from read_child_notes(:penny)) = 1, 'author reads own child note');
reset role;
select pg_temp.check((select count(*) from audit_log where table_name = 'child_notes' and action = 'read') >= 1, 'child note reads are audited');
select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from read_child_notes(:penny)) = 0, 'Roy can''t read an unshared child note');
select pg_temp.as_user(:kara);
update child_notes set shared_with = array[:roy::uuid] where person_id = :penny;
select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from read_child_notes(:penny)) = 1, 'shared child note is readable by Roy');

-- Milestones
select pg_temp.as_user(:kara);
select add_child_milestone(:penny, 'baptism', (current_date - interval '1 year')::date);
select pg_temp.fails($q$select add_child_milestone('00000000-0000-0000-0000-000000000005', 'baptism')$q$, 'no milestones outside my kids');
reset role;
select pg_temp.check((select baptized_on = (current_date - interval '1 year')::date from people where id = :penny), 'baptism milestone fills baptized_on');
select pg_temp.as_user(:kara);
select pg_temp.check((select reason like '%Penny got baptized 1 year ago today%' from today_families()), 'baptism anniversary brings the family back to Today');
select pg_temp.check((select get_family(:practice)->'kids'->0->'milestones' @> '[{"kind":"baptism"}]'), 'get_family shows milestones');

-- Parent Care Level: color + label only, never reasons; banner + gentle opener
reset role;
insert into care_levels (person_id, church_id, level, band, reasons)
values (:paula, '00000000-0000-0000-0000-00000000c001', 2, 'care_now', array['Hospital stay','Missed 4 Sundays']);
insert into care_levels (person_id, church_id, level, band, reasons)
values (:penny, '00000000-0000-0000-0000-00000000c001', 3, 'outreach', array['kid level must never show']);
select pg_temp.as_user(:kara);
select pg_temp.check((select band = 'care_now' and band_label = 'Needs care now' from my_families()), 'parent band shows as label');
select pg_temp.check((select get_family(:practice)::text not like '%Hospital%' and get_family(:practice)::text not like '%Missed%'), 'Care Level reasons never shown');
select pg_temp.check((select get_family(:practice)->>'banner' like '%caring for this family right now%'), 'banner tells them to check first');
select pg_temp.check((select get_family(:practice)->'kids'->0 ? 'band' = false and get_family(:practice)::text not like '%kid level%'), 'kids are never rated');
select pg_temp.check((select gentle and opener not like '%baptized%' from today_families()), 'red family gets a gentle opener');
select pg_temp.check((select count(*) from create_parent_cue(current_date, 's', 'b', 'q')) = 0, 'family in a hard season is left out of the cue');

-- Handoffs
select handoff_to_youth(:penny, 'Loves worship, a little shy');
select pg_temp.check((select to_pastor = :yuri::uuid from family_handoffs where kind = 'to_youth'), 'handoff goes to the youth pastor');
select flag_for_pastor(:practice, 'Paula mentioned a hard week');
select pg_temp.check((select to_pastor is not null from family_handoffs where kind = 'to_pastor'), 'flag goes to the family''s pastor');
select pg_temp.as_user(:yuri);
select pg_temp.check((select count(*) from family_handoffs where kind = 'to_youth') = 1, 'youth pastor sees the handoff');
select pg_temp.fails($q$select handoff_to_youth('00000000-0000-0000-0000-000000000003', 'x')$q$, 'only the children''s pastor hands off');

rollback;
