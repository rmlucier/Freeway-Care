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
