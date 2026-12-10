-- Freeway Care · LOCAL DEV SEED. Fake people only. Never put real congregant data here.
-- Logins (local only): roy@example.test / elissa@example.test / staff@example.test,
-- password "practice-only". These accounts exist only in local Supabase.

-- The token columns must be '' and not null, or local sign-in fails with a 500.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
                        created_at, updated_at, raw_app_meta_data, raw_user_meta_data,
                        confirmation_token, recovery_token, email_change, email_change_token_new)
values
  ('00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-000000000000','authenticated','authenticated',
   'roy@example.test', crypt('practice-only', gen_salt('bf')), now(), now(), now(), '{"provider":"email","providers":["email"]}', '{}', '', '', '', ''),
  ('00000000-0000-0000-0000-0000000000a2','00000000-0000-0000-0000-000000000000','authenticated','authenticated',
   'elissa@example.test', crypt('practice-only', gen_salt('bf')), now(), now(), now(), '{"provider":"email","providers":["email"]}', '{}', '', '', '', ''),
  ('00000000-0000-0000-0000-0000000000a3','00000000-0000-0000-0000-000000000000','authenticated','authenticated',
   'staff@example.test', crypt('practice-only', gen_salt('bf')), now(), now(), now(), '{"provider":"email","providers":["email"]}', '{}', '', '', '', ''),
  ('00000000-0000-0000-0000-0000000000b1','00000000-0000-0000-0000-000000000000','authenticated','authenticated',
   'other-church@example.test', crypt('practice-only', gen_salt('bf')), now(), now(), now(), '{"provider":"email","providers":["email"]}', '{}', '', '', '', '');

insert into public.churches (id, name, state) values
  ('00000000-0000-0000-0000-00000000c001', 'Freeway Church (practice)', 'MI'),
  ('00000000-0000-0000-0000-00000000c002', 'Other Church (isolation test)', 'OH');

insert into public.pastors (id, church_id, name, phone_e164, role, gender) values
  ('00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-00000000c001','Pastor Roy','+15550000001','admin','m'),
  ('00000000-0000-0000-0000-0000000000a2','00000000-0000-0000-0000-00000000c001','Pastor Elissa','+15550000002','pastor','f'),
  ('00000000-0000-0000-0000-0000000000a3','00000000-0000-0000-0000-00000000c001','Sam Staff','+15550000003','staff','m'),
  ('00000000-0000-0000-0000-0000000000b1','00000000-0000-0000-0000-00000000c002','Pastor Other','+15550000009','admin','m');

-- Households
insert into public.households (id, church_id, name) values
  ('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-00000000c001','Pete & Paula Practice'),
  ('00000000-0000-0000-0000-0000000000d2','00000000-0000-0000-0000-00000000c001','Dave & Dana Demo'),
  ('00000000-0000-0000-0000-0000000000d3','00000000-0000-0000-0000-00000000c001','Tina Testcase household'),
  ('00000000-0000-0000-0000-0000000000d4','00000000-0000-0000-0000-00000000c001','Mark Mockup'),
  ('00000000-0000-0000-0000-0000000000d5','00000000-0000-0000-0000-00000000c001','Sally Sample'),
  ('00000000-0000-0000-0000-0000000000d6','00000000-0000-0000-0000-00000000c002','Other church household');

-- People (all fictional; phones are 555-01xx)
insert into public.people (id, church_id, household_id, first_name, last_name, gender, birthdate, status, closeness, assigned_pastor, notes_consent, first_visit_on, phone_e164) values
  ('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000000d1','Pete','Practice','m','1978-03-14','member','close','00000000-0000-0000-0000-0000000000a1',true,null,'+15550100001'),
  ('00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000000d1','Paula','Practice','f','1980-07-02','member','regular','00000000-0000-0000-0000-0000000000a2',true,null,'+15550100002'),
  ('00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000000d1','Parker','Practice','m',(current_date - interval '16 years 3 months')::date,'regular','newer','00000000-0000-0000-0000-0000000000a1',false,null,'+15550100003'),
  ('00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000000d1','Penny','Practice','f',(current_date - interval '10 years')::date,'regular','newer',null,false,null,'+15550100004'),
  ('00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000000d2','Dave','Demo','m','1969-11-20','member','close','00000000-0000-0000-0000-0000000000a1',true,null,'+15550100005'),
  ('00000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000000d2','Dana','Demo','f','1971-01-09','member','regular','00000000-0000-0000-0000-0000000000a2',true,null,'+15550100006'),
  ('00000000-0000-0000-0000-000000000007','00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000000d3','Tina','Testcase','f','1992-05-30','regular','regular','00000000-0000-0000-0000-0000000000a2',true,null,'+15550100007'),
  ('00000000-0000-0000-0000-000000000008','00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000000d4','Mark','Mockup','m','1985-09-12','edges','newer','00000000-0000-0000-0000-0000000000a1',false,null,'+15550100008'),
  ('00000000-0000-0000-0000-000000000009','00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000000d5','Sally','Sample','f','2001-12-01','guest','newer','00000000-0000-0000-0000-0000000000a2',false,current_date - 10,'+15550100009'),
  ('00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-00000000c001',null,'Gary','Guest','m','1990-04-04','guest','newer','00000000-0000-0000-0000-0000000000a1',false,current_date - 3,'+15550100010'),
  ('00000000-0000-0000-0000-000000000011','00000000-0000-0000-0000-00000000c001',null,'Frank','Fixture','m','1955-02-17','member','regular','00000000-0000-0000-0000-0000000000a1',true,null,'+15550100011'),
  ('00000000-0000-0000-0000-000000000012','00000000-0000-0000-0000-00000000c001',null,'Wendy','Widget','f','1963-08-23','member','close','00000000-0000-0000-0000-0000000000a2',true,null,'+15550100012'),
  ('00000000-0000-0000-0000-000000000013','00000000-0000-0000-0000-00000000c001',null,'Ollie','Outlier','m','1998-06-06','edges','newer','00000000-0000-0000-0000-0000000000a1',false,null,'+15550100013'),
  ('00000000-0000-0000-0000-000000000014','00000000-0000-0000-0000-00000000c001',null,'Rita','Regular','f','1988-10-10','regular','regular','00000000-0000-0000-0000-0000000000a2',true,null,'+15550100014');
insert into public.people (id, church_id, household_id, first_name, last_name, gender, status) values
  ('00000000-0000-0000-0000-000000000099','00000000-0000-0000-0000-00000000c002','00000000-0000-0000-0000-0000000000d6','Olga','Otherchurch','f','member');

-- Threads: Pete solo (Roy), Pete+Paula couple, Parker teen thread with Pete (parent)
insert into public.threads (id, church_id, kind, label, owner_pastor) values
  ('00000000-0000-0000-0000-0000000000f1','00000000-0000-0000-0000-00000000c001','solo','Pete','00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000f2','00000000-0000-0000-0000-00000000c001','couple','Pete & Paula','00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000f3','00000000-0000-0000-0000-00000000c001','teen_parent','Parker + Pete','00000000-0000-0000-0000-0000000000a1');
insert into public.thread_members (thread_id, person_id, church_id) values
  ('00000000-0000-0000-0000-0000000000f1','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000c001'),
  ('00000000-0000-0000-0000-0000000000f2','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000c001'),
  ('00000000-0000-0000-0000-0000000000f2','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-00000000c001'),
  ('00000000-0000-0000-0000-0000000000f3','00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-00000000c001'),
  ('00000000-0000-0000-0000-0000000000f3','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000c001');

-- Groups
insert into public.groups (id, church_id, name, kind) values
  ('00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-00000000c001','Tuesday men''s group','mens'),
  ('00000000-0000-0000-0000-0000000000e2','00000000-0000-0000-0000-00000000c001','Parking team','serve_team');
insert into public.group_members (group_id, person_id, church_id, joined_on) values
  ('00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000c001','2025-09-01'),
  ('00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-00000000c001','2024-01-15'),
  ('00000000-0000-0000-0000-0000000000e2','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-00000000c001','2023-06-01'),
  ('00000000-0000-0000-0000-0000000000e2','00000000-0000-0000-0000-000000000011','00000000-0000-0000-0000-00000000c001','2022-03-01');

-- Attendance: last 12 Sundays for a few people
insert into public.attendance (person_id, church_id, service_date)
select p, '00000000-0000-0000-0000-00000000c001', (date_trunc('week', current_date)::date - 1) - (7 * w)
from unnest(array['00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000006']::uuid[]) p, generate_series(0, 11) w;
insert into public.attendance (person_id, church_id, service_date)
select '00000000-0000-0000-0000-000000000008', '00000000-0000-0000-0000-00000000c001', (date_trunc('week', current_date)::date - 1) - (7 * w) from generate_series(4, 11, 3) w;

-- Profile (shared tier)
insert into public.work (church_id, person_id, author_pastor, job_title, employer, how_its_going) values
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Shift supervisor','Practice Foundry','Nights are wearing on him');
insert into public.bible_reading (church_id, person_id, author_pastor, book_or_plan, started_on, last_mentioned) values
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-0000000000a1','Romans', current_date - 40, current_date - 30);
insert into public.interests (church_id, person_id, author_pastor, interest) values
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Michigan football'), ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-0000000000a1','fishing');
insert into public.relationships (church_id, person_id, author_pastor, name, relation, deceased_on) values
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-0000000000a1','Dave''s father','father', current_date - 300);

-- Sensitive (author-only)
insert into public.prayer_requests (church_id, person_id, author_pastor, request, outcome, check_back_on, cadence) values
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Practice prayer: job stability on night shift','Moves to days', current_date + 3, 'weekly'),
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000a2','Practice prayer: her mom''s health','Good report', current_date + 5, 'weekly');
insert into public.private_notes (church_id, person_id, author_pastor, body) values
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-0000000000a1','Practice private note (Roy only).');

-- Promises + contact log
insert into public.promises (church_id, person_id, author_pastor, promise, due_on) values
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Send Pete the men''s retreat link', current_date + 1);
insert into public.contact_events (church_id, person_id, pastor_id, channel, direction, occurred_at, source) values
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','sms','out', now() - interval '9 days','tap_to_text'),
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','sms','in',  now() - interval '9 days' + interval '40 minutes','notification'),
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-0000000000a1','sms','in',  now() - interval '20 hours','notification'),
  ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000a2','call','out', now() - interval '3 days','tap_to_call');
