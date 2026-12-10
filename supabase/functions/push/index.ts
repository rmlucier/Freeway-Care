// Supabase Edge Function entry. SUPABASE_DB_URL is provided by Supabase.
import postgres from "npm:postgres@3.4.7";
import { makePushHandler } from "./handler.ts";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { max: 2, prepare: false });
Deno.serve(makePushHandler(sql));
