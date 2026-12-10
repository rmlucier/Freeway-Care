// Supabase Edge Function entry. SUPABASE_DB_URL, SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided by Supabase.
import postgres from "npm:postgres@3.4.7";
import { makeHandler } from "./server.ts";
import { storagePhotos } from "./photos.ts";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { max: 3, prepare: false });
const base = Deno.env.get("SUPABASE_URL"), key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
Deno.serve(makeHandler(sql, base && key ? { photos: storagePhotos(base, key) } : {}));
