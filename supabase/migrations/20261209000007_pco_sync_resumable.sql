-- PCO sync runs in chunks: each call does as many PCO pages as fit in ~45s, saves where it
-- stopped (next_url), and the next call picks up there. A lease stops two calls working the same run.
alter table public.pco_sync_runs
  add column next_url text,
  add column pages int not null default 0,
  add column progress_at timestamptz,
  add column lease_until timestamptz;

-- Runs that died before this change can't be resumed (no saved position). Close them out.
update public.pco_sync_runs
   set finished_at = now(), ok = false,
       error = coalesce(error, 'Stopped before finishing (function time limit). Superseded by resumable sync.')
 where finished_at is null;
