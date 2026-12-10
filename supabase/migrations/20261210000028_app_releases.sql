-- Freeway Care · in-app updates. CI (deploy) uploads each signed APK to a private bucket; signed-in app users
-- can download it, nobody else. A second bucket with no policies holds the signing key (service role only).
insert into storage.buckets (id, name, public) values
  ('app-releases', 'app-releases', false),
  ('ci-private', 'ci-private', false)
on conflict (id) do nothing;

create policy app_releases_read on storage.objects for select to authenticated
  using (bucket_id = 'app-releases' and public.my_church_id() is not null);
