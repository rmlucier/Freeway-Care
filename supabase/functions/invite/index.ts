// Supabase Edge Function entry. SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY and SUPABASE_DB_URL are provided by Supabase.
import postgres from "npm:postgres@3.4.7";
import { makeInviteHandler } from "./handler.ts";

const URL_ = Deno.env.get("SUPABASE_URL")!;
const KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { max: 2, prepare: false });

Deno.serve(makeInviteHandler(sql, {
  async downloadUrl() {
    // A 7-day link to the latest signed APK (private bucket). After the first install the app updates itself.
    const r = await fetch(`${URL_}/storage/v1/object/sign/app-releases/app.apk`, {
      method: "POST", headers: { authorization: `Bearer ${KEY}`, apikey: KEY, "content-type": "application/json" },
      body: JSON.stringify({ expiresIn: 7 * 24 * 3600 }),
    });
    if (!r.ok) return null;
    const j = await r.json();
    return j.signedURL ? `${URL_}/storage/v1${j.signedURL}` : null;
  },
  async callerId(token) {
    const r = await fetch(`${URL_}/auth/v1/user`, { headers: { authorization: `Bearer ${token}`, apikey: KEY } });
    if (!r.ok) return null;
    return (await r.json()).id ?? null;
  },
  async createUser(email, password) {
    const r = await fetch(`${URL_}/auth/v1/admin/users`, {
      method: "POST",
      headers: { authorization: `Bearer ${KEY}`, apikey: KEY, "content-type": "application/json" },
      body: JSON.stringify({ email, password, email_confirm: true, user_metadata: { must_set_password: true } }),
    });
    if (r.status === 422) return "exists";
    if (!r.ok) throw new Error(`auth admin ${r.status}`);
    return (await r.json()).id;
  },
}));
