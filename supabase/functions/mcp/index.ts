// Supabase Edge Function entry. SUPABASE_DB_URL is provided by Supabase.
import postgres from "npm:postgres@3.4.7";
import { makeHandler } from "./server.ts";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { max: 3, prepare: false });
Deno.serve(makeHandler(sql));
