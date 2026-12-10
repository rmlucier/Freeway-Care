-- Freeway Care · Muse's form has a URL field and an API Key field. A new key revokes the old one.
create or replace function public.issue_muse_token(p_label text default 'Muse', p_church uuid default null)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare tok text; c uuid;
begin
  if auth.uid() is not null then
    if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
    c := my_church_id();
  elsif session_user in ('postgres', 'supabase_admin') then
    c := coalesce(p_church, (select min(id::text)::uuid from churches having count(*) = 1));
    if c is null then raise exception 'more than one church: pass p_church'; end if;
  else raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  -- One Muse key per church: making a new one turns off the old (e.g. a key pasted somewhere it shouldn't be).
  update mcp_tokens set revoked_at = now() where church_id = c and kind = 'muse' and revoked_at is null;
  tok := 'fwm_' || encode(gen_random_bytes(32), 'hex');
  insert into mcp_tokens (church_id, pastor_id, kind, token_hash, label)
  values (c, null, 'muse', encode(digest(tok, 'sha256'), 'hex'), p_label);
  return tok;
end $$;

