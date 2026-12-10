# Claude connector (MCP)

Streamable-HTTP MCP server on Supabase Edge Functions. One token per pastor; every tool runs as that pastor under RLS.

## Issue a token (Roy, once per pastor)
In the Supabase dashboard → SQL editor (prod):
```sql
select issue_mcp_token(id, 'Claude') from pastors where name = 'Pastor Roy';
```
Copy the `fwc_…` value it prints. It is shown once; only its hash is stored.

## Add it to Claude
Claude → Settings → Connectors → Add custom connector:
- Name: `Freeway Care`
- URL: `https://advzcmzrkqqxwlgluiws.supabase.co/functions/v1/mcp/<token>`

Treat that URL like a password. To revoke: `update mcp_tokens set revoked_at = now() where pastor_id = …;`

## Local
`npx supabase db start` then `ops/test-mcp.sh`.

## Planning Center (PCO) sync
1. Create a Personal Access Token at https://api.planningcenteronline.com/oauth/applications (bottom: "Personal Access Tokens").
2. Supabase → Edge Functions → Secrets: add `PCO_APP_ID` (Application ID) and `PCO_SECRET` (Secret).
3. Ask Claude: "sync PCO". Then "any PCO conflicts?"

Pilot (10 men only): add their PCO ids first:
```sql
insert into pco_import_allowlist (church_id, pco_id, label)
select id, '12345678', 'Dave' from churches;
```
Empty allowlist = import everyone.

## Muse signals (write-only)
Mint a Muse token (SQL editor, prod): `select issue_muse_token('Muse', (select id from churches limit 1));`
Muse's connector URL: `https://advzcmzrkqqxwlgluiws.supabase.co/functions/v1/mcp/<fwm_ token>`. It sees one tool, `add_signal` (name, event type, date, link). Nothing it sends is used until Roy confirms the person (app Today card, or `confirm_signal` in Claude).
