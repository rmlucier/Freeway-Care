// Freeway Care · connector tools (SPEC.md §11). Every tool runs inside a
// transaction as the calling pastor, so RLS limits what it can see or change.
// No tool sends a text, approves a draft, or hard-deletes anything.
import type { Sql, TransactionSql } from "npm:postgres@3.4.7";
import { checkBatchVariation, checkDraft, type Banned } from "../_shared/voice.ts";
import { syncCheckIns, syncGroups, syncPco, type FetchFn, type PcoCreds } from "../_shared/pco.ts";
import { parseIcal } from "../_shared/ical.ts";
import { checkEmail, checkStageLine } from "../_shared/comms.ts";

export class ToolError extends Error {}
type Args = Record<string, unknown>;
interface Caller { pastorId: string; churchId: string; name: string; role?: string }
/** Muse photos: copy one image into the private signal-photos bucket; delete files no longer referenced. */
export interface PhotoStore { save(churchId: string, url: string): Promise<string>; remove(paths: string[]): Promise<void> }
export interface Deps { pcoFetch?: FetchFn; pcoCreds?: PcoCreds; calFetch?: (url: string) => Promise<string>; photos?: PhotoStore }
export interface Tool {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
  annotations?: Record<string, unknown>;
  run?: (tx: TransactionSql, args: Args, caller: Caller) => Promise<unknown>;
  runSystem?: (sql: Sql, args: Args, caller: Caller, deps: Deps) => Promise<unknown>;
  /** Who may list and call it. Default: admin + pastor. Kids/youth pastors get only the family tools. */
  roles?: string[];
}
export const PASTOR_ROLES = ["admin", "pastor"];
export const FAMILY_ROLES = ["children_pastor", "youth_pastor"];
export const canUse = (t: Tool, role: string) => (t.roles ?? PASTOR_ROLES).includes(role);

// ── helpers ────────────────────────────────────────────────────────────────
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

function str(a: Args, k: string, required = true): string | null {
  const v = a[k];
  if (v === undefined || v === null || v === "") {
    if (required) throw new ToolError(`Missing "${k}".`);
    return null;
  }
  if (typeof v !== "string") throw new ToolError(`"${k}" must be text.`);
  return v.trim();
}
function date(a: Args, k: string, required = false): string | null {
  const v = str(a, k, required);
  if (v !== null && !DATE.test(v)) throw new ToolError(`"${k}" must be a date like 2026-12-31.`);
  return v;
}
function oneOf<T extends string>(a: Args, k: string, allowed: readonly T[], required = true): T | null {
  const v = str(a, k, required);
  if (v !== null && !allowed.includes(v as T)) throw new ToolError(`"${k}" must be one of: ${allowed.join(", ")}.`);
  return v as T | null;
}
/** Clients with a cached tool list can send new flags as text ("true"). Anything unclear is refused, never read as false. */
function bool(a: Args, k: string): boolean {
  const v = a[k];
  if (v === true || v === "true") return true;
  if (v === undefined || v === null || v === false || v === "false") return false;
  throw new ToolError(`${k} must be true or false.`);
}

const PRAYER_CATEGORIES = ["health", "work", "family", "finances", "faith", "relationships", "grief", "other"] as const;
const P = { type: "string", description: "Person's name (\"Dave Demo\", \"Dave\") or id" };
const obj = (props: Record<string, unknown>, required: string[] = []) =>
  ({ type: "object", properties: props, required, additionalProperties: false });

/** Resolve a name or id to exactly one person. Ambiguity is an error with candidates. */
async function person(tx: TransactionSql, ref: string | null): Promise<{ id: string; name: string }> {
  if (!ref) throw new ToolError(`Missing "person".`);
  const rows = UUID.test(ref)
    ? await tx`select id, concat_ws(' ', first_name, last_name) as name from people where id = ${ref}`
    : await tx`
        select id, concat_ws(' ', first_name, last_name) as name, status from people
        where status not in ('deceased')
          and (lower(concat_ws(' ', first_name, last_name)) = lower(${ref})
            or lower(concat_ws(' ', nickname, last_name)) = lower(${ref})
            or lower(first_name) = lower(${ref}) or lower(nickname) = lower(${ref})
            or lower(last_name) = lower(${ref}))
        order by first_name, last_name limit 10`;
  if (rows.length === 0) throw new ToolError(`No one found for "${ref}". Try search_people.`);
  if (rows.length > 1) {
    throw new ToolError(`"${ref}" matches ${rows.length} people: ${rows.map((r) => `${r.name} (${r.id})`).join("; ")}. Ask the pastor which one, then use the id.`);
  }
  return { id: rows[0].id, name: rows[0].name };
}

// ── read tools ─────────────────────────────────────────────────────────────
const readTools: Tool[] = [
  {
    name: "search_people",
    description: "Find people by name, job, employer, interest, gift/skill, or group. Returns basics and last contact. Use before writing when unsure who someone is.",
    inputSchema: obj({ query: { type: "string" } }, ["query"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const q = `%${str(a, "query")}%`;
      return await tx`
        select p.id, concat_ws(' ', p.first_name, p.last_name) as name, p.nickname, p.status,
               ap.name as assigned_pastor,
               (select max(occurred_at) from contact_events c where c.person_id = p.id) as last_contact_at,
               array_remove(array[
                 case when concat_ws(' ', p.first_name, p.last_name, p.nickname) ilike ${q} then 'name' end,
                 case when exists (select 1 from work w where w.person_id = p.id and concat_ws(' ', w.job_title, w.employer) ilike ${q}) then 'work' end,
                 case when exists (select 1 from interests i where i.person_id = p.id and i.interest ilike ${q}) then 'interest' end,
                 case when exists (select 1 from gifts_skills g where g.person_id = p.id and g.skill ilike ${q}) then 'gift/skill' end,
                 case when exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and g.name ilike ${q}) then 'group' end
               ], null) as matched_on
        from people p left join pastors ap on ap.id = p.assigned_pastor
        where concat_ws(' ', p.first_name, p.last_name, p.nickname) ilike ${q}
           or exists (select 1 from work w where w.person_id = p.id and concat_ws(' ', w.job_title, w.employer) ilike ${q})
           or exists (select 1 from interests i where i.person_id = p.id and i.interest ilike ${q})
           or exists (select 1 from gifts_skills g where g.person_id = p.id and g.skill ilike ${q})
           or exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and g.name ilike ${q})
        order by p.first_name, p.last_name limit 25`;
    },
  },
  {
    name: "get_person",
    description: "Everything the pastor can see about one person: basics, household, work, Bible, goals, dreams, family, gifts, interests, groups, connections, promises, life events, recent contacts, and care items (prayer, pressure points, private notes, quick notes) they authored or were shared. Care-item reads are audited. Never use care items in drafts or openers.",
    inputSchema: obj({ person: P, include_care: { type: "boolean", description: "Default true" } }, ["person"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const [basics] = await tx`
        select p.*, h.name as household, ap.name as assigned_pastor_name, age_years(p.birthdate) as age
        from people p left join households h on h.id = p.household_id left join pastors ap on ap.id = p.assigned_pastor
        where p.id = ${p.id}`;
      // A rough age is stored as a birthdate; never hand it out as a real birthday.
      basics.age_is_estimate = basics.estimated_birthdate !== null && String(basics.birthdate) === String(basics.estimated_birthdate);
      if (basics.age_is_estimate) basics.birthdate = null;
      if (basics.age_is_estimate && basics.kid_age_unknown) basics.age = "under 16, exact age unknown";
      delete basics.estimated_birthdate; delete basics.kid_age_unknown;
      const care = a.include_care !== false;
      const out: Record<string, unknown> = {
        basics,
        household: await tx`select id, concat_ws(' ', first_name, last_name) as name,
                              case when kid_age_unknown and birthdate = estimated_birthdate then null else age_years(birthdate) end as age
                            from people where household_id = ${basics.household_id} and id <> ${p.id}`,
        work: await tx`select job_title, employer, since, how_its_going, current from work where person_id = ${p.id} order by current desc, since desc nulls last`,
        bible: await tx`select book_or_plan, started_on, last_mentioned, finished_on from bible_reading where person_id = ${p.id} order by started_on desc nulls last`,
        goals: await tx`select goal, target_timeframe, status from life_goals where person_id = ${p.id}`,
        dreams: await tx`select dream from dreams where person_id = ${p.id}`,
        family: await tx`select name, relation, birthdate, anniversary, deceased_on from relationships where person_id = ${p.id}`,
        gifts_skills: await tx`select skill, kind from gifts_skills where person_id = ${p.id}`,
        interests: (await tx`select interest from interests where person_id = ${p.id}`).map((r) => r.interest),
        groups: await tx`select g.name, g.kind, gm.joined_on from group_members gm join groups g on g.id = gm.group_id where gm.person_id = ${p.id}`,
        connections: await tx`
          select c.kind, c.since, concat_ws(' ', o.first_name, o.last_name) as with
          from connections c join people o on o.id = case when c.person_a = ${p.id} then c.person_b else c.person_a end
          where ${p.id} in (c.person_a, c.person_b)`,
        promises: await tx`select id, promise, due_on, status, done_on from promises where person_id = ${p.id} order by status, due_on nulls last`,
        life_events: await tx`select id, event_type, event_date, note, acknowledged from life_events where person_id = ${p.id} order by event_date desc nulls last`,
        recent_contacts: await tx`
          select c.occurred_at, c.channel, c.direction, pa.name as pastor
          from contact_events c join pastors pa on pa.id = c.pastor_id
          where c.person_id = ${p.id} order by c.occurred_at desc limit 15`,
      };
      if (care) {
        out.care = {
          prayer: await tx`select id, request, outcome, asked_on, check_back_on, cadence, status, answered_on, how_god_provided, testimony_ok from read_prayer_requests(${p.id}::uuid, null)`,
          pressure_points: await tx`select id, description, since, resolved_on from read_pressure_points(${p.id}::uuid, null)`,
          private_notes: await tx`select id, body, created_at from read_private_notes(${p.id}::uuid, null)`,
          quick_notes: await tx`select id, body, created_at, filed_at from read_quick_notes(${p.id}::uuid, null, false)`,
          _rule: "Care items are for the pastor's eyes. Never put them in a draft, opener, or anything sent.",
        };
      }
      return out;
    },
  },
  {
    name: "list_candidates",
    description: "People in the care pool and their conversation status: last outbound/inbound, days since a real two-way conversation, whether the newest text the app saw is theirs (waiting_on_you; not a to-do, replies sent from Messages aren't seen), open promises, birthdays in the next 14 days. The care pool is people with a recent signal (attended in 8 weeks, contact in 90 days, new guest, needs care, or a pastor marked them regular/edges), not every PCO record. Defaults to the pastor's own people.",
    inputSchema: obj({ scope: { type: "string", enum: ["mine", "all"] }, limit: { type: "integer" } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a, c) => {
      const mine = (a.scope ?? "mine") === "mine";
      const limit = Math.min(Number(a.limit ?? 40), 200);
      return await tx`
        with s as (
          select p.id, concat_ws(' ', p.first_name, p.last_name) as name, p.status, p.do_not_text, p.needs_care,
                 max(c.occurred_at) filter (where c.direction = 'out') as last_out,
                 max(c.occurred_at) filter (where c.direction = 'in') as last_in,
                 p.birthdate, p.estimated_birthdate
          from people p left join contact_events c on c.person_id = p.id
          where in_care_pool(p)
            and (not ${mine} or p.assigned_pastor = ${c.pastorId})
            and (p.birthdate is null or age_years(p.birthdate) >= 18)
          group by p.id
        )
        select s.id, s.name, s.status, s.needs_care, s.do_not_text, s.last_out, s.last_in,
               (s.last_in is not null and (s.last_out is null or s.last_in > s.last_out)) as waiting_on_you,
               case when s.last_in is not null and s.last_out is not null
                    then (current_date - least(s.last_in, s.last_out)::date) end as days_since_conversation,
               (select count(*) from promises pr where pr.person_id = s.id and pr.status = 'open')::int as open_promises,
               coalesce(next_occurrence(nullif(s.birthdate, s.estimated_birthdate)) - current_date <= 14, false) as birthday_soon
        from s
        order by s.needs_care desc, days_since_conversation desc nulls first
        limit ${limit}`;
    },
  },
  {
    name: "list_promises",
    description: "The pastor's promises (\"I'll send him…\"). Status open (default), done, dropped, or overdue.",
    inputSchema: obj({ status: { type: "string", enum: ["open", "done", "dropped", "overdue"] }, mine_only: { type: "boolean" } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a, c) => {
      const s = (a.status as string) ?? "open";
      const mineOnly = a.mine_only !== false;
      return await tx`
        select pr.id, concat_ws(' ', p.first_name, p.last_name) as person, pr.promise, pr.due_on, pr.status, pa.name as by
        from promises pr join people p on p.id = pr.person_id left join pastors pa on pa.id = pr.author_pastor
        where (not ${mineOnly} or pr.author_pastor = ${c.pastorId})
          and case ${s} when 'overdue' then pr.status = 'open' and pr.due_on < current_date else pr.status = ${s} end
        order by pr.due_on nulls last limit 100`;
    },
  },
  {
    name: "list_prayer",
    description: "Prayer requests the pastor can see: open, due (check-back today or earlier), answered, or all. Audited read. Never quote these in drafts.",
    inputSchema: obj({ status: { type: "string", enum: ["open", "due", "answered", "all"] } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const s = (a.status as string) ?? "open";
      return await tx`
        select r.id, concat_ws(' ', p.first_name, p.last_name) as person, r.request, r.outcome, r.check_back_on,
               r.cadence, r.status, r.answered_on, r.how_god_provided, r.testimony_ok
        from read_prayer_requests(null, null) r join people p on p.id = r.person_id
        where case ${s} when 'all' then true
                        when 'due' then r.status in ('open','ongoing') and r.check_back_on <= current_date
                        when 'open' then r.status in ('open','ongoing')
                        else r.status = 'answered' end
        order by r.check_back_on nulls last`;
    },
  },
  {
    name: "list_unfiled_notes",
    description: "The pastor's quick notes not yet filed into structured fields. Use add_prayer_request, add_promise, add_profile_item, etc. to file them, then file_note to mark done.",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx, _a, c) => await tx`
      select n.id, n.body, n.created_at, n.person_id, concat_ws(' ', p.first_name, p.last_name) as person
      from read_quick_notes(null, null, true) n left join people p on p.id = n.person_id
      where n.author_pastor = ${c.pastorId}
      order by n.created_at`,
  },
];

// ── write tools ────────────────────────────────────────────────────────────
const writeTools: Tool[] = [
  {
    name: "log_contact",
    description: "Record a conversation or attempt (metadata only, never what was said). direction 'out' = pastor reached out, 'in' = they reached the pastor.",
    inputSchema: obj({
      person: P,
      channel: { type: "string", enum: ["sms", "call", "in_person", "video", "email", "card"] },
      direction: { type: "string", enum: ["out", "in"] },
      when: { type: "string", description: "ISO timestamp; default now" },
    }, ["person", "channel", "direction"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const when = str(a, "when", false);
      if (when && isNaN(Date.parse(when))) throw new ToolError(`"when" must be an ISO timestamp.`);
      const [r] = await tx`
        insert into contact_events (person_id, pastor_id, channel, direction, occurred_at, source)
        values (${p.id}, auth.uid(), ${oneOf(a, "channel", ["sms", "call", "in_person", "video", "email", "card"])},
                ${oneOf(a, "direction", ["out", "in"])}, coalesce(${when}::timestamptz, now()), 'claude')
        returning id, occurred_at`;
      return { logged: r, person: p.name };
    },
  },
  {
    name: "add_note",
    description: "Save a quick note about a person (what the pastor told you after a conversation). Private to the pastor until filed or shared. Leave person empty if you can't tell who it's about.",
    inputSchema: obj({ person: { ...P, description: "Optional" }, text: { type: "string" } }, ["text"]),
    run: async (tx, a) => {
      const ref = str(a, "person", false);
      const p = ref ? await person(tx, ref) : null;
      const [r] = await tx`
        insert into quick_notes (person_id, author_pastor, body, source)
        values (${p?.id ?? null}, auth.uid(), ${str(a, "text")}, 'claude') returning id`;
      return { saved: r.id, person: p?.name ?? null };
    },
  },
  {
    name: "file_note",
    description: "Mark a quick note as filed after you've turned it into structured items (prayer, promise, profile, life event...). Optionally attach it to a person.",
    inputSchema: obj({ note_id: { type: "string" }, person: { ...P, description: "Optional, if the note wasn't matched yet" } }, ["note_id"]),
    run: async (tx, a) => {
      const ref = str(a, "person", false);
      const p = ref ? await person(tx, ref) : null;
      const r = await tx`
        update quick_notes set filed_at = now(), person_id = coalesce(${p?.id ?? null}::uuid, person_id)
        where id = ${str(a, "note_id")} and author_pastor = auth.uid() returning id`;
      if (!r.length) throw new ToolError("Note not found (or not yours).");
      return { filed: r[0].id };
    },
  },
  {
    name: "update_person",
    description: "Change basics on one person: path_stage, next_step, closeness, rhythm_days, preferred_channel, nickname, do_not_text, exclude_from_care (true for the pastor's own record, their household or staff: off every care list), rough_age (a guess in years for a child with no birthday on file, 0 to 17; never guess it yourself), under_16 (true when the pastor says someone is a kid but doesn't know the age). Changing status, needs_care, exclude_from_care or my_list needs confirmed=true after the pastor says yes. my_list: true puts someone on this pastor's own list, false takes them off (needs confirmed=true; the app's \"Sort my guys\" deck does it by swipe).",
    inputSchema: obj({
      person: P,
      path_stage: { type: "string", enum: ["guest", "connect", "cultivate", "contribute", "lead"] },
      next_step: { type: "string" },
      closeness: { type: "string", enum: ["close", "regular", "newer"] },
      rhythm_days: { type: "integer" },
      preferred_channel: { type: "string", enum: ["text", "call", "in_person", "email"] },
      nickname: { type: "string" },
      do_not_text: { type: "boolean" },
      rough_age: { type: "integer", minimum: 0, maximum: 17 },
      under_16: { type: "boolean" },
      exclude_from_care: { type: "boolean" },
      my_list: { type: "boolean" },
      status: { type: "string", enum: ["guest", "regular", "member", "edges", "moved", "left", "deceased"] },
      needs_care: { type: "boolean" },
      needs_care_note: { type: "string" },
      confirmed: { type: "boolean", description: "Required for status, needs_care, exclude_from_care or my_list changes" },
    }, ["person"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      if ((a.status !== undefined || a.needs_care !== undefined || a.exclude_from_care !== undefined || a.my_list !== undefined) && !bool(a, "confirmed")) {
        throw new ToolError("Status, needs_care, exclude_from_care and my_list changes need the pastor's yes. Ask, then call again with confirmed=true.");
      }
      const set: Record<string, unknown> = {};
      for (const k of ["path_stage", "next_step", "closeness", "preferred_channel", "nickname", "status", "needs_care_note"]) {
        if (a[k] !== undefined) set[k] = a[k];
      }
      if (a.rhythm_days !== undefined) set.rhythm_days = Number(a.rhythm_days);
      if (a.do_not_text !== undefined) set.do_not_text = bool(a, "do_not_text");
      if (a.exclude_from_care !== undefined) set.exclude_from_care = bool(a, "exclude_from_care");
      if (a.needs_care !== undefined) {
        set.needs_care = bool(a, "needs_care");
        set.needs_care_since = bool(a, "needs_care") ? new Date() : null;
      }
      const age = a.rough_age === undefined ? undefined : Number(a.rough_age);
      const kid = bool(a, "under_16");
      if (kid && age !== undefined) throw new ToolError("Use rough_age or under_16, not both.");
      const mine = a.my_list === undefined ? undefined : bool(a, "my_list");
      if (!Object.keys(set).length && age === undefined && !kid && mine === undefined) throw new ToolError("Nothing to change.");
      if (Object.keys(set).length) {
        const r = await tx`update people set ${tx(set)} where id = ${p.id} returning id`;
        if (!r.length) throw new ToolError("Not allowed to change this person.");
      }
      if (age !== undefined) await tx`select set_rough_age(${p.id}, ${age})`;
      if (kid) await tx`select set_under_16(${p.id})`;
      // Adding from Claude leaves them in the swipe deck, so the pastor still gets the last word.
      if (mine !== undefined) await tx`select sort_my_list(${p.id}, ${mine ? "on" : "off"}, ${!mine})`;
      return { updated: p.name, fields: [...Object.keys(set), ...(mine === undefined ? [] : ["my_list"]), ...(age === undefined ? [] : ["rough_age"]), ...(kid ? ["under_16"] : [])] };
    },
  },
  {
    name: "add_profile_item",
    description: "Add a fact to someone's profile. kind: work (job_title, employer, how_its_going), bible (book_or_plan), goal (goal, target_timeframe), dream (dream), family (name, relation, birthdate, anniversary, deceased_on), gift (skill, gift_kind), interest (interest). Needs notes consent except family dates.",
    inputSchema: obj({
      person: P,
      kind: { type: "string", enum: ["work", "bible", "goal", "dream", "family", "gift", "interest"] },
      job_title: { type: "string" }, employer: { type: "string" }, how_its_going: { type: "string" },
      book_or_plan: { type: "string" }, goal: { type: "string" }, target_timeframe: { type: "string" },
      dream: { type: "string" }, name: { type: "string" }, relation: { type: "string" },
      birthdate: { type: "string" }, anniversary: { type: "string" }, deceased_on: { type: "string" },
      skill: { type: "string" }, gift_kind: { type: "string", enum: ["trade", "professional", "spiritual_gift", "hobby", "language"] },
      interest: { type: "string" },
    }, ["person", "kind"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const kind = oneOf(a, "kind", ["work", "bible", "goal", "dream", "family", "gift", "interest"]);
      const [ok] = await tx`select notes_consent from people where id = ${p.id}`;
      if (kind !== "family" && !ok.notes_consent) {
        throw new ToolError(`${p.name} hasn't given notes consent, so only basics, family dates and promises are kept. The pastor can ask: "I keep a few notes so I can pray for you and remember what matters to you. Is that okay?"`);
      }
      switch (kind) {
        case "work":
          await tx`update work set current = false where person_id = ${p.id} and current`;
          await tx`insert into work (person_id, job_title, employer, how_its_going, since)
                   values (${p.id}, ${str(a, "job_title", false)}, ${str(a, "employer", false)}, ${str(a, "how_its_going", false)}, current_date)`;
          break;
        case "bible":
          await tx`insert into bible_reading (person_id, book_or_plan, started_on, last_mentioned)
                   values (${p.id}, ${str(a, "book_or_plan")}, current_date, current_date)`;
          break;
        case "goal":
          await tx`insert into life_goals (person_id, goal, target_timeframe) values (${p.id}, ${str(a, "goal")}, ${str(a, "target_timeframe", false)})`;
          break;
        case "dream":
          await tx`insert into dreams (person_id, dream) values (${p.id}, ${str(a, "dream")})`;
          break;
        case "family":
          await tx`insert into relationships (person_id, name, relation, birthdate, anniversary, deceased_on)
                   values (${p.id}, ${str(a, "name", false)}, ${str(a, "relation")}, ${date(a, "birthdate")}, ${date(a, "anniversary")}, ${date(a, "deceased_on")})`;
          break;
        case "gift":
          await tx`insert into gifts_skills (person_id, skill, kind) values (${p.id}, ${str(a, "skill")}, ${oneOf(a, "gift_kind", ["trade", "professional", "spiritual_gift", "hobby", "language"], false)})`;
          break;
        case "interest":
          await tx`insert into interests (person_id, interest) values (${p.id}, ${str(a, "interest")})`;
          break;
      }
      return { added: kind, person: p.name };
    },
  },
  {
    name: "add_prayer_request",
    description: "Add a prayer request (private to this pastor unless shared). Ask what 'answered' would look like (outcome) and when to check back.",
    inputSchema: obj({
      person: P, request: { type: "string" }, outcome: { type: "string" },
      check_back_on: { type: "string", description: "YYYY-MM-DD" },
      cadence: { type: "string", enum: ["once", "weekly", "monthly"] },
      category: { type: "string", enum: [...PRAYER_CATEGORIES], description: "Theme, counted church-wide without names (Wednesday summary)" },
    }, ["person", "request"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const [r] = await tx`
        insert into prayer_requests (person_id, author_pastor, request, outcome, check_back_on, cadence)
        values (${p.id}, auth.uid(), ${str(a, "request")}, ${str(a, "outcome", false)}, ${date(a, "check_back_on")},
                ${oneOf(a, "cadence", ["once", "weekly", "monthly"], false) ?? "once"})
        returning id, church_id`;
      const cat = oneOf(a, "category", PRAYER_CATEGORIES, false);
      if (cat) await tx`insert into prayer_categories (prayer_request_id, church_id, category) values (${r.id}, ${r.church_id}, ${cat})`;
      return { added: r.id, person: p.name };
    },
  },
  {
    name: "update_prayer_request",
    description: "Change a prayer request's check-back date, cadence, outcome, or status (open/ongoing/closed). Use mark_prayer_answered for answered prayers.",
    inputSchema: obj({
      id: { type: "string" }, check_back_on: { type: "string" }, outcome: { type: "string" },
      cadence: { type: "string", enum: ["once", "weekly", "monthly"] },
      status: { type: "string", enum: ["open", "ongoing", "closed"] },
    }, ["id"]),
    run: async (tx, a) => {
      const set: Record<string, unknown> = {};
      if (a.check_back_on !== undefined) set.check_back_on = date(a, "check_back_on");
      if (a.outcome !== undefined) set.outcome = str(a, "outcome");
      if (a.cadence !== undefined) set.cadence = oneOf(a, "cadence", ["once", "weekly", "monthly"]);
      if (a.status !== undefined) set.status = oneOf(a, "status", ["open", "ongoing", "closed"]);
      if (!Object.keys(set).length) throw new ToolError("Nothing to change.");
      const r = await tx`update prayer_requests set ${tx(set)} where id = ${str(a, "id")} returning id`;
      if (!r.length) throw new ToolError("Prayer request not found (or not yours to change).");
      return { updated: r[0].id };
    },
  },
  {
    name: "mark_prayer_answered",
    description: "Mark a prayer request answered. Ask the pastor how God provided, and whether the person is OK sharing it as a testimony.",
    inputSchema: obj({ id: { type: "string" }, how_god_provided: { type: "string" }, testimony_ok: { type: "boolean" } }, ["id"]),
    run: async (tx, a) => {
      const r = await tx`
        update prayer_requests set status = 'answered', answered_on = current_date,
               how_god_provided = ${str(a, "how_god_provided", false)}, testimony_ok = ${bool(a, "testimony_ok")}
        where id = ${str(a, "id")} returning id`;
      if (!r.length) throw new ToolError("Prayer request not found (or not yours).");
      return { answered: r[0].id };
    },
  },
  {
    name: "add_pressure_point",
    description: "Record something weighing on a person (private to this pastor unless shared).",
    inputSchema: obj({ person: P, description: { type: "string" }, since: { type: "string" } }, ["person", "description"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const [r] = await tx`insert into pressure_points (person_id, author_pastor, description, since)
                           values (${p.id}, auth.uid(), ${str(a, "description")}, ${date(a, "since")}) returning id`;
      return { added: r.id, person: p.name };
    },
  },
  {
    name: "resolve_pressure_point",
    description: "Mark a pressure point resolved.",
    inputSchema: obj({ id: { type: "string" } }, ["id"]),
    run: async (tx, a) => {
      const r = await tx`update pressure_points set resolved_on = current_date where id = ${str(a, "id")} returning id`;
      if (!r.length) throw new ToolError("Not found (or not yours).");
      return { resolved: r[0].id };
    },
  },
  {
    name: "add_promise",
    description: "Record something the pastor said they'd do (\"I'll send him the retreat link Friday\").",
    inputSchema: obj({ person: P, promise: { type: "string" }, due_on: { type: "string" } }, ["person", "promise"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const [r] = await tx`insert into promises (person_id, promise, due_on)
                           values (${p.id}, ${str(a, "promise")}, ${date(a, "due_on")}) returning id`;
      return { added: r.id, person: p.name };
    },
  },
  {
    name: "complete_promise",
    description: "Mark a promise done.",
    inputSchema: obj({ id: { type: "string" } }, ["id"]),
    run: async (tx, a) => {
      const r = await tx`update promises set status = 'done', done_on = current_date where id = ${str(a, "id")} returning id`;
      if (!r.length) throw new ToolError("Promise not found.");
      return { done: r[0].id };
    },
  },
  {
    name: "add_life_event",
    description: "Record a life event (baby, hospital, new job, death in family, ...).",
    inputSchema: obj({
      person: P,
      event_type: { type: "string", enum: ["baby", "engagement", "wedding", "hospital", "surgery", "death_in_family", "move", "new_job", "job_loss", "graduation", "retirement", "baptism", "salvation", "first_visit", "joined_group", "started_serving", "other"] },
      event_date: { type: "string" }, note: { type: "string" },
    }, ["person", "event_type"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const [r] = await tx`insert into life_events (person_id, event_type, event_date, note, source)
                           values (${p.id}, ${str(a, "event_type")}, ${date(a, "event_date")}, ${str(a, "note", false)}, 'pastor')
                           returning id`;
      return { added: r.id, person: p.name };
    },
  },
  {
    name: "add_connection",
    description: "Record that two people know each other (friends, coworkers, invited_by, ...).",
    inputSchema: obj({
      person: P, other: P,
      kind: { type: "string", enum: ["invited_by", "friends", "small_group", "serves_with", "coworkers", "neighbors", "introduced_by_pastor"] },
      since: { type: "string" },
    }, ["person", "other", "kind"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const o = await person(tx, str(a, "other"));
      await tx`insert into connections (person_a, person_b, kind, since)
               values (${p.id}, ${o.id}, ${str(a, "kind")}, ${date(a, "since")}) on conflict do nothing`;
      return { connected: [p.name, o.name], kind: a.kind };
    },
  },
  {
    name: "snooze_person",
    description: "Pause suggestions for a person until a date (\"on vacation\", \"asked for space\").",
    inputSchema: obj({ person: P, until: { type: "string" }, reason: { type: "string" } }, ["person", "until"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      await tx`insert into snoozes (person_id, pastor_id, until, reason)
               values (${p.id}, auth.uid(), ${date(a, "until", true)}, ${str(a, "reason", false)})
               on conflict (person_id, pastor_id) do update set until = excluded.until, reason = excluded.reason`;
      return { snoozed: p.name, until: a.until };
    },
  },
];

// ── PCO sync (§10) ─────────────────────────────────────────────────────────
const pcoTools: Tool[] = [
  {
    name: "pco_sync",
    description: "Admin only. Pull people, households, phones, emails and birthdays from Planning Center. Works in chunks of about 45 seconds: if the result says done=false, call pco_sync again (keep calling until done=true); it resumes where it stopped. Pastor-edited fields are never overwritten; differences become conflicts to review. People PCO marks inactive are not imported.",
    inputSchema: obj({}),
    runSystem: async (sql, _a, c, deps) => {
      const creds = deps.pcoCreds ?? { appId: Deno.env.get("PCO_APP_ID") ?? "", secret: Deno.env.get("PCO_SECRET") ?? "" };
      if (!creds.appId || !creds.secret) throw new ToolError("PCO isn't connected yet: PCO_APP_ID and PCO_SECRET are missing from Supabase secrets.");
      const r = await syncPco(sql, c.churchId, creds, deps.pcoFetch);
      // People done → pull recent kids' check-ins into attendance. A failure here doesn't undo the people sync.
      let checkins: unknown = undefined, groups: unknown = undefined;
      if (r.done && !r.busy) {
        try { checkins = await syncCheckIns(sql, c.churchId, creds, deps.pcoFetch); }
        catch (e) { checkins = { error: `Check-ins not synced: ${(e as Error).message}. People sync is fine.` }; }
        try { groups = await syncGroups(sql, c.churchId, creds, deps.pcoFetch); }
        catch (e) { groups = { error: `Groups/teams not synced: ${(e as Error).message}. People sync is fine.` }; }
      }
      const note = r.busy ? "Another sync is working right now. Wait a minute, then call pco_sync again."
        : !r.done ? `Not finished: ${r.pages} PCO pages done so far. Call pco_sync again to continue.`
        : r.conflicts ? "Done. Some fields differ between PCO and what a pastor entered (often a shared family phone). Use list_pco_conflicts."
        : "Done.";
      return { ...r, checkins, groups, note };
    },
  },
  {
    name: "pco_sync_status",
    description: "When PCO last synced, what changed, and how many conflicts are waiting.",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => ({
      last_runs: await tx`
        select started_at, finished_at, pages, seen, created, updated, skipped, conflicts, error,
               case when finished_at is not null then (case when ok then 'finished' else 'failed' end)
                    when lease_until > now() then 'working now'
                    else 'paused: call pco_sync to continue' end as state
        from pco_sync_runs order by started_at desc limit 5`,
      open_conflicts: (await tx`select count(*)::int as n from pco_conflicts where resolved_at is null`)[0].n,
    }),
  },
  {
    name: "list_pco_conflicts",
    description: "Fields where PCO and the app disagree (a pastor edited it here, PCO changed it there). Show both values and ask the pastor which to keep.",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => await tx`
      select c.id, concat_ws(' ', p.first_name, p.last_name) as person, c.field, c.app_value, c.pco_value, c.note, c.detected_at
      from pco_conflicts c join people p on p.id = c.person_id where c.resolved_at is null order by c.detected_at`,
  },
  {
    name: "resolve_pco_conflict",
    description: "Settle one PCO conflict after the pastor decides: keep_app (keep what's in the app) or take_pco (use PCO's value).",
    inputSchema: obj({ id: { type: "string" }, resolution: { type: "string", enum: ["keep_app", "take_pco"] } }, ["id", "resolution"]),
    run: async (tx, a) => {
      await tx`select resolve_pco_conflict(${str(a, "id")}::uuid, ${oneOf(a, "resolution", ["keep_app", "take_pco"])})`;
      return { resolved: a.id, resolution: a.resolution };
    },
  },
];

// ── Attendance + care pool (adults are marked by staff; kids come from PCO Check-Ins) ──
function lastSunday(): string {
  const d = new Date(); d.setUTCDate(d.getUTCDate() - d.getUTCDay());
  return d.toISOString().slice(0, 10);
}
async function resolveMany(tx: TransactionSql, refs: string[]) {
  const found: { id: string; name: string }[] = [];
  const unresolved: string[] = [];
  for (const ref of refs) {
    try { found.push(await person(tx, ref)); } catch (e) { unresolved.push((e as Error).message); }
  }
  return { found, unresolved };
}

const attendanceTools: Tool[] = [
  {
    name: "set_attendance_pattern",
    description: "Set how often someone comes to church, from what the pastor already knows (\"Aaron hasn't come in 3 years\", \"Dave comes every Sunday except hunting season\"). weekly, often (2–3× a month), monthly, few_months (every few months), holidays (holidays only), rarely (not in a year+), or clear. Feeds their connectedness ring and the care pool. Nobody marks attendance each Sunday.",
    inputSchema: obj({ person: P, pattern: { type: "string", enum: ["weekly", "often", "monthly", "few_months", "holidays", "rarely", "clear"] } }, ["person", "pattern"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const pat = oneOf(a, "pattern", ["weekly", "often", "monthly", "few_months", "holidays", "rarely", "clear"]);
      const [r] = await tx`select set_attend_pattern(${p.id}::uuid, ${pat === "clear" ? null : pat}) as label`;
      return { person: p.name, comes: r.label ?? "not set" };
    },
  },
  {
    name: "undo_contact_log",
    description: "Undo a contact the pastor logged by mistake (e.g. tapped Call by accident). Removes the pastor's most recent logged contact with this person in the last 14 days, optionally only of one channel. Audited.",
    inputSchema: obj({ person: P, channel: { type: "string", enum: ["sms", "call", "in_person", "video", "email", "card"] } }, ["person"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const ch = oneOf(a, "channel", ["sms", "call", "in_person", "video", "email", "card"], false);
      const [c] = await tx`select id, channel, occurred_at from contact_events where person_id = ${p.id} and pastor_id = auth.uid()
        and occurred_at > now() - interval '14 days' and (${ch}::text is null or channel = ${ch}) order by occurred_at desc limit 1`;
      if (!c) throw new ToolError(`No contact with ${p.name} logged by you in the last 14 days${ch ? ` (${ch})` : ""}.`);
      await tx`select remove_contact(${c.id})`;
      return { person: p.name, removed: { channel: c.channel, when: c.occurred_at } };
    },
  },
  {
    name: "cleanup_queue",
    description: "Admin: people-database clean-up. Progress (archived / kept / left to sort) plus the next people to sort, likely regulars first, each with why (group, serving, last check-in, family active, possible duplicate). Show them to the pastor and ask Keep / Fringe / Archive.",
    inputSchema: obj({ limit: { type: "integer" } }), annotations: { readOnlyHint: true },
    run: async (tx, a) => ({ progress: (await tx`select cleanup_progress() as p`)[0].p,
      next: await tx`select * from triage_queue(${Number(a.limit ?? 20)})` }),
  },
  {
    name: "sort_people",
    description: "Admin: apply the pastor's Keep / Fringe / Archive (or undo) decisions. keep = in the care pool; fringe = in the pool, comes rarely; archive = out of lists and the pool, not deleted, reversible with undo. Only after the pastor says which.",
    inputSchema: obj({ decisions: { type: "array", items: { type: "object", properties: { person: P, choice: { type: "string", enum: ["keep", "fringe", "archive", "undo"] } }, required: ["person", "choice"] } } }, ["decisions"]),
    run: async (tx, a) => {
      const done: string[] = [];
      for (const d of (a.decisions as { person: string; choice: string }[]) ?? []) {
        const p = await person(tx, d.person);
        await tx`select triage_person(${p.id}::uuid, ${d.choice})`;
        done.push(`${p.name}: ${d.choice}`);
      }
      return { done };
    },
  },
  {
    name: "mark_not_ours",
    description: "Admin: someone in Planning Center who isn't a Freeway person (gave once, belongs to another church, moved away, deceased). Hides them everywhere, permanently across PCO syncs; not deleted (PCO would re-import). reason: other_church (note = which church), donor, moved, deceased, other. Undo with sort_people choice undo.",
    inputSchema: obj({ person: P, reason: { type: "string", enum: ["other_church", "donor", "moved", "deceased", "other"] }, note: { type: "string" } }, ["person", "reason"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      await tx`select mark_not_ours(${p.id}::uuid, ${oneOf(a, "reason", ["other_church", "donor", "moved", "deceased", "other"])}, ${str(a, "note", false)})`;
      return { person: p.name, hidden: true };
    },
  },
  {
    name: "archive_inactive",
    description: "Admin: archive everyone not yet sorted with no sign of life for N years (no check-in, contact, group, serving, recent first visit, or active family). Call with confirmed=false first to show the count and a sample; confirmed=true only after the pastor says yes. Nothing is deleted.",
    inputSchema: obj({ years: { type: "integer" }, confirmed: { type: "boolean" } }),
    run: async (tx, a) => (await tx`select archive_inactive(${Number(a.years ?? 3)}, ${bool(a, "confirmed")}) as r`)[0].r,
  },
  {
    name: "care_pool_summary",
    description: "How many people are in the database vs. the care pool, and why they're in it (kids' check-ins, how-often-they-come set by staff, groups/serve teams, confirmed by a pastor, new guest, recent contact). Also this pastor's list: how many are on it and how many are still to sort in the app (Today, Sort my list).",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => {
      const [pool] = await tx`
      select count(*)::int as all_people,
             count(*) filter (where in_care_pool(p))::int as in_pool,
             count(*) filter (where in_care_pool(p) and (p.birthdate is null or age_years(p.birthdate) >= 18))::int as adults_in_pool,
             count(*) filter (where exists (select 1 from attendance a where a.person_id = p.id and a.service_date >= current_date - 56))::int as attended_8_weeks,
             count(*) filter (where exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived and g.kind = 'serve_team'))::int as on_serve_team,
             count(*) filter (where exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived and g.kind <> 'serve_team'))::int as in_group,
             count(*) filter (where p.care_confirmed_at is not null)::int as confirmed_by_pastor,
             count(*) filter (where p.attend_pattern is not null)::int as attendance_pattern_set
      from people p where p.status not in ('moved','left','deceased')`;
      if (!(await tx`select is_pastoral() as ok`)[0].ok) return pool;
      const deck = await tx`select on_my_list, remaining, my_count from my_list_deck(1)`;
      return { ...pool, on_my_list: deck[0]?.my_count ?? null, still_to_sort: deck[0]?.remaining ?? 0 };
    },
  },
  {
    name: "suggest_care_pool",
    description: "People in the database who are NOT in the care pool yet but probably attend: PCO members, guests from the last year, and family of people already in the pool. Show the list to the pastor; whoever they confirm, pass to add_to_care_pool.",
    inputSchema: obj({ limit: { type: "integer" } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const limit = Math.min(Number(a.limit ?? 100), 300);
      return await tx`
        select p.id, concat_ws(' ', p.first_name, p.last_name) as name, p.status,
               array_remove(array[
                 case when p.status = 'member' then 'PCO member' end,
                 case when p.first_visit_on >= current_date - 365 then 'first visit ' || p.first_visit_on end,
                 case when exists (select 1 from people f where f.household_id = p.household_id and f.id <> p.id and in_care_pool(f))
                      then 'family is in the pool' end
               ], null) as reasons
        from people p
        where not in_care_pool(p) and not p.exclude_from_care and p.status not in ('moved','left','deceased')
          and (p.birthdate is null or age_years(p.birthdate) >= 18)
          and (p.status = 'member' or p.first_visit_on >= current_date - 365
               or exists (select 1 from people f where f.household_id = p.household_id and f.id <> p.id and in_care_pool(f)))
        order by cardinality(array_remove(array[
                   case when p.status = 'member' then 1 end,
                   case when p.first_visit_on >= current_date - 365 then 1 end], null)) desc, p.last_name, p.first_name
        limit ${limit}`;
    },
  },
  {
    name: "add_to_care_pool",
    description: "Put several people in the care pool at once (their status is not changed). Only after the pastor has confirmed the list: confirmed=true.",
    inputSchema: obj({ people: { type: "array", items: { type: "string" } }, confirmed: { type: "boolean" } }, ["people"]),
    run: async (tx, a) => {
      if (!bool(a, "confirmed")) throw new ToolError("Show the pastor the list first. Call again with confirmed=true once they say yes.");
      const { found, unresolved } = await resolveMany(tx, (a.people as string[] | undefined) ?? []);
      for (const p of found) await tx`update people set care_confirmed_at = coalesce(care_confirmed_at, now()) where id = ${p.id}`;
      return { added: found.map((p) => p.name), unresolved };
    },
  },
];

// ── Today, rhythm, voice (§8, §12, §12a) ──────────────────────────────────
async function draftCheck(tx: TransactionSql, text: string, kind: "opener" | "batch", personId: string | null) {
  const banned = await tx`select phrase, is_regex, scope from banned_phrases` as unknown as Banned[];
  const [vp] = await tx`select profile_md from voice_profiles where pastor_id = auth.uid()`;
  const closeness = personId ? (await tx`select closeness from people where id = ${personId}`)[0]?.closeness : null;
  return checkDraft(text, banned, { kind, closeness, profileMd: vp?.profile_md });
}

const todayTools: Tool[] = [
  {
    name: "get_today",
    description: "The pastor's Today list: pinned (needs care, or one of their texts mentioned something hard) plus the week's list with the reason for each and whether to text or call. Monday starts with everyone in the pastor's care pool; each day after shows whoever hasn't been reached, skipped or snoozed yet. Someone who texted back is done for the week: never tell the pastor to reply, they run the thread themselves. What a text mentioned is private: never put it in an opener or draft. Same list the app shows.",
    inputSchema: obj({}),
    run: async (tx) => {
      const rest = (await tx`select pastor_resting() as r`)[0].r;
      const rows = await tx`select * from get_today()`;
      return { resting_today: rest, items: rows };
    },
  },
  {
    name: "care_queue",
    description: "Everyone in the pastor's care pool who is due or flagged today, best first, with the reason. Use it to choose today's picks or to answer 'who am I behind on'. Never show internal numbers (overdue_by, streak) to the pastor.",
    inputSchema: obj({ limit: { type: "integer" } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => await tx`select person_id, name, reason, suggest, overdue_by, unanswered_streak from care_queue() limit ${Math.min(Number(a.limit ?? 25), 100)}`,
  },
  {
    name: "set_daily_picks",
    description: "Set today's picks with openers (the 6:00 job, or when the pastor asks). Max 3. Openers follow the pastor's voice profile and §12a: under 160 chars, usually a question, one personal reference, nothing sensitive. Openers that break the rules are rejected with reasons: rewrite and call again.",
    inputSchema: obj({ picks: { type: "array", items: obj({ person: P, reason: { type: "string" }, opener: { type: "string" } }, ["person", "reason"]) } }, ["picks"]),
    run: async (tx, a) => {
      const picks = (a.picks as Args[] | undefined) ?? [];
      if (picks.length > 3) throw new ToolError("Max 3 picks a day.");
      const problems: string[] = [];
      const resolved: { id: string; name: string; reason: string; opener: string | null }[] = [];
      for (const pk of picks) {
        const p = await person(tx, str(pk, "person"));
        const opener = str(pk, "opener", false);
        if (opener) {
          const v = await draftCheck(tx, opener, "opener", p.id);
          if (v.length) problems.push(`${p.name}: ${v.join("; ")}`);
        }
        resolved.push({ id: p.id, name: p.name, reason: str(pk, "reason")!, opener });
      }
      if (problems.length) throw new ToolError(`Rewrite these openers (nothing was saved): ${problems.join(" | ")}`);
      for (const r of resolved) await tx`select set_daily_pick(${r.id}, ${r.reason}, ${r.opener})`;
      return { picked: resolved.map((r) => r.name) };
    },
  },
  {
    name: "check_draft",
    description: "Check a text against the pastor's voice profile and the banned-phrase list before showing it. Returns the problems (empty = ok). Rewrite until it passes; never show the pastor a failing draft.",
    inputSchema: obj({ text: { type: "string" }, kind: { type: "string", enum: ["opener", "batch"] }, person: P }, ["text"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const pid = a.person ? (await person(tx, str(a, "person"))).id : null;
      const problems = await draftCheck(tx, str(a, "text")!, (oneOf(a, "kind", ["opener", "batch"], false) ?? "opener"), pid);
      return { ok: problems.length === 0, problems };
    },
  },
  {
    name: "get_voice_profile",
    description: "The pastor's own voice profile (how they text) and sample count. Read it before drafting any text for them.",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => {
      const [v] = await tx`select profile_md, cardinality(samples) as samples, updated_at from voice_profiles where pastor_id = auth.uid()`;
      const edits = await tx`select original, edited, context, created_at from draft_edits where pastor_id = auth.uid() order by created_at desc limit 20`;
      return v ? { ...v, recent_edits: edits } : { profile_md: null, note: "No voice profile yet. Ask the pastor to paste 40-50 of their real texts to church people, then build one with update_voice_profile." };
    },
  },
  {
    name: "update_voice_profile",
    description: "Save the pastor's voice profile (markdown: typical length, capitalization, punctuation, sign-offs, go-to phrases, emoji habits, how they open and ask, close friends vs newer people) and/or add sample texts. Samples are the pastor's own texts; don't include other people's messages.",
    inputSchema: obj({ profile_md: { type: "string" }, add_samples: { type: "array", items: { type: "string" } } }),
    run: async (tx, a, c) => {
      const md = str(a, "profile_md", false);
      const add = ((a.add_samples as string[] | undefined) ?? []).map((x) => String(x).trim()).filter(Boolean);
      if (!md && !add.length) throw new ToolError("Give profile_md and/or add_samples.");
      await tx`insert into voice_profiles (pastor_id, church_id, profile_md, samples)
               values (auth.uid(), ${c.churchId}, ${md ?? ""}, ${add})
               on conflict (pastor_id) do update set
                 profile_md = coalesce(${md}, voice_profiles.profile_md),
                 samples = voice_profiles.samples || ${add}::text[], updated_at = now()`;
      const [v] = await tx`select cardinality(samples) as n from voice_profiles where pastor_id = auth.uid()`;
      return { saved: true, samples: v.n };
    },
  },
  {
    name: "record_draft_edit",
    description: "Save how the pastor changed a draft before sending (before/after). Used weekly to tune the voice profile.",
    inputSchema: obj({ original: { type: "string" }, edited: { type: "string" }, context: { type: "string", enum: ["opener", "batch"] } }, ["original", "edited"]),
    run: async (tx, a, c) => {
      await tx`insert into draft_edits (church_id, pastor_id, original, edited, context)
               values (${c.churchId}, auth.uid(), ${str(a, "original")}, ${str(a, "edited")}, ${oneOf(a, "context", ["opener", "batch"], false) ?? "opener"})`;
      return { saved: true };
    },
  },
];


// ── Batches (step 11). Claude drafts; only the app approves and sends. Admin only (RLS). ──
async function batchRef(tx: TransactionSql, ref: string | null) {
  if (!ref) throw new ToolError(`Missing "batch".`);
  const rows = UUID.test(ref)
    ? await tx`select id, name, status from batches where id = ${ref}`
    : await tx`select id, name, status from batches where lower(name) = lower(${ref}) and status not in ('done','cancelled') order by created_at desc`;
  if (!rows.length) throw new ToolError(`No batch "${ref}" (batches are for the admin pastor).`);
  return rows[0] as { id: string; name: string; status: string };
}

/** Resolve a recipient: a thread id/label, or a person (solo text). */
async function recipient(tx: TransactionSql, d: Args): Promise<{ person_id: string | null; thread_id: string | null; name: string }> {
  const t = str(d, "thread", false);
  if (t) {
    const rows = UUID.test(t) ? await tx`select id, label from threads where id = ${t}` : await tx`select id, label from threads where lower(label) = lower(${t})`;
    if (rows.length !== 1) throw new ToolError(`Thread "${t}" ${rows.length ? "is ambiguous" : "not found"}.`);
    return { person_id: null, thread_id: rows[0].id, name: rows[0].label ?? "thread" };
  }
  const p = await person(tx, str(d, "person"));
  return { person_id: p.id, thread_id: null, name: p.name };
}

const batchTools: Tool[] = [
  {
    name: "create_batch",
    description: "Start a seasonal batch (Christmas Eve, Easter, custom). Admin pastor only. Then add_drafts, then finish_drafting. You can never approve or send: the pastor reviews each draft and sends from the app.",
    inputSchema: obj({ name: { type: "string" }, occasion: { type: "string" } }, ["name"]),
    run: async (tx, a) => {
      const [b] = await tx`insert into batches (name, occasion) values (${str(a, "name")}, ${str(a, "occasion", false)}) returning id, name, status`;
      return b;
    },
  },
  {
    name: "add_drafts",
    description: "Add drafts to a batch: one per person (solo) or per thread (couple/teen_parent; name both people in the text). Every draft is checked against the pastor's voice and banned phrases, and the whole batch for variation (no two drafts share their first 4 words, no pattern over 20%). If anything fails, nothing is saved: rewrite and call again. Never put prayer, pressure points, private notes, or ratings in a draft. Max 80 per batch. Under-18s only through a teen_parent thread; do-not-text people are refused.",
    inputSchema: obj({
      batch: { type: "string", description: "Batch name or id" },
      drafts: { type: "array", items: obj({ person: P, thread: { type: "string", description: "Thread label or id (instead of person)" }, body: { type: "string" } }, ["body"]) },
    }, ["batch", "drafts"]),
    run: async (tx, a) => {
      const b = await batchRef(tx, str(a, "batch"));
      if (!["draft", "review"].includes(b.status)) throw new ToolError(`Batch "${b.name}" is ${b.status}; it can't take drafts.`);
      const list = (a.drafts as Args[] | undefined) ?? [];
      if (!list.length) throw new ToolError("No drafts given.");
      const problems: string[] = [];
      const rows: { person_id: string | null; thread_id: string | null; body: string; name: string }[] = [];
      const [{ occasion }] = await tx`select occasion from batches where id = ${b.id}`;
      for (const d of list) {
        const r = await recipient(tx, d);
        let body = str(d, "body")!;
        if (body.includes("{link}")) {
          if (!occasion?.startsWith("push:") || !r.person_id) throw new ToolError("{link} works only in a push batch, to one person.");
          const [{ l }] = await tx`select push_link(${occasion.slice(5)}::uuid, ${r.person_id}) as l`;
          if (!l) throw new ToolError(`No response link for ${r.name}: the push page isn't hosted yet (set_push_page_url), or they're not in the push.`);
          body = body.replaceAll("{link}", l);
        }
        const v = await draftCheck(tx, body, "batch", r.person_id);
        if (v.length) problems.push(`${r.name}: ${v.join("; ")}`);
        rows.push({ ...r, body });
      }
      const existing = await tx`select body from drafts where batch_id = ${b.id} and status <> 'skipped'`;
      const variation = checkBatchVariation([...existing.map((e) => e.body as string), ...rows.map((r) => r.body)]);
      if (problems.length || variation.length) {
        throw new ToolError(`Rewrite (nothing was saved): ${[...problems, ...variation].join(" | ")}`);
      }
      const [{ n }] = await tx`select coalesce(max(sort_order), 0)::int as n from drafts where batch_id = ${b.id}`;
      let i = n;
      for (const r of rows) {
        await tx`insert into drafts (batch_id, person_id, thread_id, body, sort_order)
                 values (${b.id}, ${r.person_id}, ${r.thread_id}, ${r.body}, ${++i})`;
      }
      return { batch: b.name, added: rows.map((r) => r.name) };
    },
  },
  {
    name: "update_draft",
    description: "Rewrite one pending draft (same voice, banned-phrase and variation checks). Approved or sent drafts can't be changed here.",
    inputSchema: obj({ draft: { type: "string", description: "Draft id" }, body: { type: "string" } }, ["draft", "body"]),
    run: async (tx, a) => {
      const id = str(a, "draft")!;
      if (!UUID.test(id)) throw new ToolError(`"draft" must be an id from get_batch.`);
      const [d] = await tx`select id, batch_id, person_id, status from drafts where id = ${id}`;
      if (!d) throw new ToolError("Draft not found.");
      if (d.status !== "pending") throw new ToolError(`Draft is ${d.status}; only pending drafts can be rewritten.`);
      const body = str(a, "body")!;
      const v = await draftCheck(tx, body, "batch", d.person_id);
      const others = await tx`select body from drafts where batch_id = ${d.batch_id} and id <> ${id} and status <> 'skipped'`;
      v.push(...checkBatchVariation([...others.map((o) => o.body as string), body]));
      if (v.length) throw new ToolError(`Rewrite (nothing was saved): ${v.join(" | ")}`);
      await tx`update drafts set body = ${body} where id = ${id}`;
      return { ok: true };
    },
  },
  {
    name: "list_batches",
    description: "Batches with counts by status.",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => tx`
      select b.id, b.name, b.occasion, b.status, b.created_at,
             count(d.*)::int as drafts,
             count(*) filter (where d.status = 'sent')::int as sent,
             count(*) filter (where d.status in ('approved','sending'))::int as to_send
      from batches b left join drafts d on d.batch_id = b.id
      group by b.id order by b.created_at desc limit 20`,
  },
  {
    name: "get_batch",
    description: "One batch with every draft: recipient, text, status (pending/approved/skipped/sent/failed/manual/unknown).",
    inputSchema: obj({ batch: { type: "string" } }, ["batch"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const b = await batchRef(tx, str(a, "batch"));
      const drafts = await tx`
        select d.id, coalesce(t.label, concat_ws(' ', p.first_name, p.last_name)) as recipient, d.body, d.status, d.sent_at, d.error
        from drafts d left join people p on p.id = d.person_id left join threads t on t.id = d.thread_id
        where d.batch_id = ${b.id} order by d.sort_order`;
      return { ...b, drafts };
    },
  },
  {
    name: "finish_drafting",
    description: "Tell the app the drafts are ready for the pastor to review (status → review). This does not approve or send anything; the pastor swipes through each draft in the app and presses Send.",
    inputSchema: obj({ batch: { type: "string" } }, ["batch"]),
    run: async (tx, a) => {
      const b = await batchRef(tx, str(a, "batch"));
      if (b.status !== "draft") throw new ToolError(`Batch is already ${b.status}.`);
      const bodies = (await tx`select body from drafts where batch_id = ${b.id}`).map((r) => r.body as string);
      if (!bodies.length) throw new ToolError("Add drafts first.");
      const v = checkBatchVariation(bodies);
      if (v.length) throw new ToolError(`Fix variation first: ${v.join(" | ")}`);
      await tx`update batches set status = 'review' where id = ${b.id}`;
      return { batch: b.name, drafts: bodies.length, next: "The pastor reviews and sends in the app (Batches)." };
    },
  },
];

// ── Wednesday summary (§12). Claude writes it from the data; the app shows the latest. ──
const summaryTools: Tool[] = [
  {
    name: "get_summary_data",
    description: "Data for the Wednesday summary: past rhythm (names only), answered prayers (yours, testimony-ok flagged), overdue promises, next 14 days of birthdays/anniversaries/death anniversaries, guests and their 6-week status, path stage changes, church prayer themes (categories only), leaders who might be carrying a lot (write 'Might be carrying a lot: …' with a suggestion: a thank-you, a week off, share the load). scope 'church' (admin) returns one block per pastor; answered prayers stay with their author. Write the summary in plain words, then save_summary.",
    inputSchema: obj({ scope: { type: "string", enum: ["me", "church"] } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a, c) => {
      const intros = await tx`select person, introduce_name as introduce_to, reasons from suggest_introductions(null, 3)`;
      const carrying = await tx`select name, roles, signals from leader_care(${(oneOf(a, "scope", ["me", "church"], false) ?? "me") === "me"}) where cardinality(signals) > 0`;
      if ((oneOf(a, "scope", ["me", "church"], false) ?? "me") === "me") return { ...(await tx`select weekly_summary_data() as d`)[0].d, introductions: intros,
        milestones_next_14_days: await tx`select name, milestone, on_date, years from milestones_upcoming(14)`,
        leaders_might_be_carrying_a_lot: carrying };
      if (c.role !== "admin") throw new ToolError("The church-wide summary is for the admin pastor.");
      const ps = await tx`select id from pastors where church_id = my_church_id() and role in ('admin','pastor') order by name`;
      const out = [];
      for (const p of ps) out.push((await tx`select weekly_summary_data(${p.id}::uuid) as d`)[0].d);
      return { pastors: out, introductions: intros, leaders_might_be_carrying_a_lot: carrying };
    },
  },
  {
    name: "save_summary",
    description: "Save this week's summary (markdown) so it shows in the app. combined=true (admin) saves the church-wide one both pastors see. Never include prayer details, pressure points, or private notes in the combined summary.",
    inputSchema: obj({ body_md: { type: "string" }, combined: { type: "boolean" } }, ["body_md"]),
    run: async (tx, a, c) => {
      const combined = bool(a, "combined");
      if (combined && c.role !== "admin") throw new ToolError("The combined summary is for the admin pastor.");
      const [r] = await tx`
        insert into weekly_summaries (church_id, pastor_id, week_of, body_md)
        values (my_church_id(), ${combined ? null : c.pastorId}, date_trunc('week', current_date)::date, ${str(a, "body_md")})
        on conflict (church_id, pastor_id, week_of) do update set body_md = excluded.body_md, created_at = now()
        returning id, week_of`;
      return r;
    },
  },
];

// ── Rest (§13a.3): no picks, no notifications on a day off or vacation. ──
const DAYS = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"] as const;
const restTools: Tool[] = [
  {
    name: "set_day_off",
    description: "Set the pastor's weekly day off (no picks or notifications that day), or 'none' to clear it.",
    inputSchema: obj({ day: { type: "string", enum: [...DAYS, "none"] } }, ["day"]),
    run: async (tx, a) => {
      const day = oneOf(a, "day", [...DAYS, "none"])!;
      await tx`delete from pastor_rest where pastor_id = auth.uid() and weekday is not null`;
      if (day !== "none") await tx`insert into pastor_rest (church_id, pastor_id, weekday) values (my_church_id(), auth.uid(), ${DAYS.indexOf(day as typeof DAYS[number])})`;
      return { day_off: day };
    },
  },
  {
    name: "add_time_off",
    description: "Add a vacation or time-off range (inclusive). No picks or notifications during it.",
    inputSchema: obj({ starts_on: { type: "string" }, ends_on: { type: "string" }, note: { type: "string" } }, ["starts_on", "ends_on"]),
    run: async (tx, a) => {
      const s = date(a, "starts_on", true)!, e = date(a, "ends_on", true)!;
      if (e < s) throw new ToolError("ends_on is before starts_on.");
      const [r] = await tx`insert into pastor_rest (church_id, pastor_id, starts_on, ends_on, note)
                           values (my_church_id(), auth.uid(), ${s}, ${e}, ${str(a, "note", false)}) returning id`;
      return { id: r.id, starts_on: s, ends_on: e };
    },
  },
  {
    name: "list_time_off",
    description: "The pastor's day off and upcoming time off, and whether today is a rest day.",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => {
      const rows = await tx`select id, weekday, starts_on, ends_on, note from pastor_rest
                            where pastor_id = auth.uid() and (weekday is not null or ends_on >= current_date) order by starts_on nulls first`;
      const [t] = await tx`select pastor_resting() as r`;
      return { resting_today: t.r, rest: rows.map((r) => ({ ...r, weekday: r.weekday === null ? null : DAYS[r.weekday] })) };
    },
  },
];

// ── Care Level (§8b) + Paul/Timothy. Pastors/staff only. Never put a level, band or reason
//    in a text, draft, batch, email or export, and never tell the person. ──
const BANDS = ["care_now", "outreach", "connection", "next_step", "thriving", "new"] as const;
const NEVER = "Internal to pastors/staff: never mention it in a text, draft, batch or to the person.";
const careTools: Tool[] = [
  {
    name: "care_level",
    description: `One person's Care Level (1–10, or 'new' in their first 6 weeks), band, and the plain reasons behind it. ${NEVER}`,
    inputSchema: obj({ person: { type: "string" } }, ["person"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const [r] = await tx`select * from care_level_list() where person_id = ${p.id}`;
      if (!r) throw new ToolError(`${p.name} has no Care Level (under 16, moved, or excluded from care).`);
      return r;
    },
  },
  {
    name: "list_by_care_level",
    description: `Everyone in one band (care_now 1–2, outreach 3–4, connection 5–6, next_step 7–8, thriving 9–10, new), lowest first, with reasons and assigned pastor. Omit band for counts per band. ${NEVER}`,
    inputSchema: obj({ band: { type: "string", enum: [...BANDS] } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const band = oneOf(a, "band", BANDS, false);
      if (!band) return await tx`select band, count(*)::int as people from care_level_list() group by band order by min(coalesce(level, 0))`;
      return await tx`select * from care_level_list(${band})`;
    },
  },
  {
    name: "override_care_level",
    description: "Pastors only. Pin someone's Care Level with a one-line reason (required) until a date (default 30 days). level null clears the pin.",
    inputSchema: obj({ person: { type: "string" }, level: { type: ["integer", "null"], minimum: 1, maximum: 10 }, reason: { type: "string" }, until: { type: "string" } }, ["person", "level", "reason"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const level = a.level === null ? null : Number(a.level);
      if (level !== null && !(Number.isInteger(level) && level >= 1 && level <= 10)) throw new ToolError("level must be 1–10 or null.");
      const until = date(a, "until");
      await tx`select override_care_level(${p.id}::uuid, ${level}::int, ${str(a, "reason")}, coalesce(${until}::date, current_date + 30))`;
      return (await tx`select * from care_level_list() where person_id = ${p.id}`)[0];
    },
  },
  {
    name: "get_mentorships",
    description: "Someone's Paul (mentor), Timothys (people they mentor) and Barnabas, with rhythm, last meeting and whether it has stalled (no meeting in 2× rhythm). Omit person for all live mentorships.",
    inputSchema: obj({ person: { type: "string" } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const ref = str(a, "person", false);
      const pid = ref ? (await person(tx, ref)).id : null;
      return await tx`
        select m.id, m.kind, m.status, m.focus, m.rhythm_days, m.started_on, m.last_met_on, m.ended_on,
               concat_ws(' ', coalesce(a.nickname, a.first_name), a.last_name) as paul,
               concat_ws(' ', coalesce(b.nickname, b.first_name), b.last_name) as timothy,
               case when ${pid}::uuid is null then null when m.mentee_id = ${pid}::uuid then 'their_paul' else 'their_timothy' end as role,
               m.status = 'active' and coalesce(m.last_met_on, m.started_on) < current_date - 2 * m.rhythm_days as stalled
        from mentorships m join people a on a.id = m.mentor_id join people b on b.id = m.mentee_id
        where (${pid}::uuid is null and m.status in ('proposed','active','paused'))
           or m.mentor_id = ${pid}::uuid or m.mentee_id = ${pid}::uuid
        order by m.status, m.started_on desc`;
    },
  },
  {
    name: "suggest_mentor",
    description: "2–3 possible Pauls for someone: same gender, Care Level 8–10, path stage contribute/lead preferred, fewer than 2 active Timothys, with one-line reasons (shared groups, life stage). Claude suggests; the pastor decides and asks.",
    inputSchema: obj({ person: { type: "string" } }, ["person"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      return await tx`
        with me as (select id, gender, birthdate from people where id = ${p.id}),
        c as (
          select x.id, concat_ws(' ', coalesce(x.nickname, x.first_name), x.last_name) as name, l.level, x.path_stage,
                 (select count(*) from mentorships m where m.mentor_id = x.id and m.status = 'active' and m.kind = 'paul_timothy')::int as timothys,
                 (select string_agg(g.name, ', ') from group_members g1 join group_members g2 on g2.group_id = g1.group_id and g2.person_id = me.id
                    join groups g on g.id = g1.group_id where g1.person_id = x.id and not g.archived) as shared_groups,
                 abs(extract(year from age(x.birthdate)) - extract(year from age(me.birthdate)))::int as age_gap
          from people x cross join me join care_level_list() l on l.person_id = x.id
          where x.id <> me.id and x.gender is not distinct from me.gender and l.level >= 8
            and (x.birthdate is null or age_years(x.birthdate) >= 21)
            and not exists (select 1 from mentorships m where m.mentor_id = x.id and m.mentee_id = me.id and m.status <> 'completed'))
        select id, name, array_remove(array[
                 'Care Level ' || level,
                 case when path_stage in ('contribute','lead') then 'path: ' || path_stage end,
                 case when timothys = 0 then 'no Timothys yet' else timothys || ' Timothy' end,
                 case when shared_groups is not null then 'both in ' || shared_groups end,
                 case when age_gap between 5 and 25 then 'a season or two ahead' end], null) as reasons
        from c where timothys < 2
        order by (path_stage in ('contribute','lead')) desc nulls last, (shared_groups is not null) desc, level desc, timothys
        limit 3`;
    },
  },
  {
    name: "start_mentorship",
    description: "Record a Paul/Timothy (or Barnabas) pairing after the pastor has asked both and they said yes (status active), or as 'proposed' before asking. Same gender unless allow_cross_gender. A Timothy under 18 needs parent_approved=true and group settings only.",
    inputSchema: obj({
      paul: { type: "string" }, timothy: { type: "string" }, kind: { type: "string", enum: ["paul_timothy", "barnabas"] },
      status: { type: "string", enum: ["proposed", "active"] }, focus: { type: "string" }, rhythm_days: { type: "integer", minimum: 1, maximum: 90 },
      parent_approved: { type: "boolean" }, allow_cross_gender: { type: "boolean" },
    }, ["paul", "timothy"]),
    run: async (tx, a) => {
      const m = await person(tx, str(a, "paul")), t = await person(tx, str(a, "timothy"));
      const [g] = await tx`select (select gender from people where id = ${m.id}) as a, (select gender from people where id = ${t.id}) as b`;
      if (g.a && g.b && g.a !== g.b && !bool(a, "allow_cross_gender")) throw new ToolError(`${m.name} and ${t.name} are not the same gender. Mentoring pairs are same-gender by default.`);
      const [r] = await tx`
        insert into mentorships (mentor_id, mentee_id, kind, status, focus, rhythm_days, parent_approved)
        values (${m.id}, ${t.id}, ${oneOf(a, "kind", ["paul_timothy", "barnabas"], false) ?? "paul_timothy"},
                ${oneOf(a, "status", ["proposed", "active"], false) ?? "active"}, ${str(a, "focus", false)},
                ${a.rhythm_days ? Number(a.rhythm_days) : 14}, ${bool(a, "parent_approved")})
        returning id, status`;
      return { ...r, paul: m.name, timothy: t.name };
    },
  },
  {
    name: "log_mentor_meeting",
    description: "Note that a Paul and Timothy met (default today). Activates a proposed pairing.",
    inputSchema: obj({ mentorship_id: { type: "string" }, met_on: { type: "string" } }, ["mentorship_id"]),
    run: async (tx, a) => {
      const [r] = await tx`update mentorships set last_met_on = coalesce(${date(a, "met_on")}::date, current_date),
                             status = case when status = 'proposed' then 'active' else status end
                           where id = ${str(a, "mentorship_id")} and status <> 'completed' returning id, status, last_met_on`;
      if (!r) throw new ToolError("No live mentorship with that id. Use get_mentorships.");
      return r;
    },
  },
  {
    name: "end_mentorship",
    description: "Pause or complete a mentorship. Completing it moves the Timothy's path stage forward one step (2 Tim 2:2).",
    inputSchema: obj({ mentorship_id: { type: "string" }, outcome: { type: "string", enum: ["paused", "completed"] }, note: { type: "string" } }, ["mentorship_id", "outcome"]),
    run: async (tx, a) => {
      const outcome = oneOf(a, "outcome", ["paused", "completed"])!;
      const [r] = await tx`update mentorships set status = ${outcome}, ended_on = case when ${outcome} = 'completed' then current_date end,
                             notes = coalesce(${str(a, "note", false)}, notes)
                           where id = ${str(a, "mentorship_id")} and status <> 'completed' returning id, mentee_id, kind`;
      if (!r) throw new ToolError("No live mentorship with that id. Use get_mentorships.");
      if (outcome === "completed" && r.kind === "paul_timothy") {
        await tx`update people set path_stage = case path_stage when 'guest' then 'connect' when 'connect' then 'cultivate'
                   when 'cultivate' then 'contribute' when 'contribute' then 'lead' else coalesce(path_stage, 'cultivate') end
                 where id = ${r.mentee_id}`;
      }
      return { id: r.id, status: outcome };
    },
  },
];

// ── Connectedness rings (§8c): the second and last rating. Same rules as Care Level.
//    Claude never records a vibe check: a vibe is a human tap in the app. ──
const RINGS = ["core", "connected", "fringe", "new"] as const;
const ringTools: Tool[] = [
  {
    name: "connectedness",
    description: `One person's ring (core, connected, fringe, or new), the reasons, and data vs. staff vibe. ${NEVER} Never use it to withhold care or leadership.`,
    inputSchema: obj({ person: { type: "string" } }, ["person"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const [r] = await tx`select * from connectedness_list() where person_id = ${p.id}`;
      if (!r) throw new ToolError(`${p.name} has no ring (under 16, moved, or excluded from care).`);
      return r;
    },
  },
  {
    name: "list_by_ring",
    description: `Everyone in one ring with reasons, Care Level band and assigned pastor. Omit ring for counts per ring. disagreements_only=true lists where data and staff vibe are two rings apart. ${NEVER}`,
    inputSchema: obj({ ring: { type: "string", enum: [...RINGS] }, disagreements_only: { type: "boolean" } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const ring = oneOf(a, "ring", RINGS, false);
      if (bool(a, "disagreements_only")) return await tx`select * from connectedness_list(${ring}) where disagree`;
      if (!ring) return await tx`select ring, count(*)::int as people from connectedness_list() group by ring`;
      return await tx`select * from connectedness_list(${ring})`;
    },
  },
  {
    name: "ring_movement",
    description: `Who moved rings in the last N days (default 30). 'out' = dropped a ring (consider a pick, an invite, or asking someone close to them); 'in' = moved inward (celebrate the thing they joined, never the ring). ${NEVER}`,
    inputSchema: obj({ days: { type: "integer", minimum: 7, maximum: 365 } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => await tx`select * from ring_movement(${a.days ? Number(a.days) : 30}::int)`,
  },
  {
    name: "override_ring",
    description: "Pastors only. Pin someone's ring (core, connected, fringe) with a one-line reason until a date (default 90 days). ring null clears the pin.",
    inputSchema: obj({ person: { type: "string" }, ring: { type: ["string", "null"], enum: ["core", "connected", "fringe", null] }, reason: { type: "string" }, until: { type: "string" } }, ["person", "ring", "reason"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const ring = a.ring === null ? null : oneOf(a, "ring", ["core", "connected", "fringe"]);
      const until = date(a, "until");
      await tx`select override_ring(${p.id}::uuid, ${ring}, ${str(a, "reason")}, coalesce(${until}::date, current_date + 90))`;
      return (await tx`select * from connectedness_list() where person_id = ${p.id}`)[0];
    },
  },
];

// ── Network view (§8b): who's mentoring whom, who's out of reach, introductions, next steps. ──
const NEXT_STEP: Record<string, string> = {
  guest: "a second visit and a real conversation; invite to lunch after church",
  connect: "join a small group or a serve team",
  cultivate: "a Paul (mentor) or the next class",
  contribute: "lead something small, or be a Paul to someone",
  lead: "raise up the next leader (2 Tim 2:2)",
};
const networkTools: Tool[] = [
  {
    name: "network_overview",
    description: `How the church is being knit together: Paul → Timothy generations, available Pauls (Care Level 9–10, under 2 Timothys), mentorship counts (active, proposed, stalled, new this week), and out-of-reach count with men/women and the first three. ${NEVER}`,
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => (await tx`select network_overview() as o`)[0].o,
  },
  {
    name: "out_of_reach",
    description: `Everyone not touched by the network (no Paul, no group/team, ≤1 connection; only tied to others out of reach; or no real conversation in 2× rhythm), lowest Care Level first, with reasons. ${NEVER}`,
    inputSchema: obj({ gender: { type: "string", enum: ["m", "f"] } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const g = oneOf(a, "gender", ["m", "f"], false);
      return await tx`select person_id, name, gender, reasons, care_band from out_of_reach() where ${g}::text is null or gender = ${g}`;
    },
  },
  {
    name: "suggest_introductions",
    description: "1–3 introductions: someone who needs connection + a Core, thriving person of the same gender they'd likely click with, with reasons. Give person for introductions for one person. The pastor decides and makes the intro; after, record it with add_connection kind introduced_by_pastor.",
    inputSchema: obj({ person: { type: "string" }, limit: { type: "integer", minimum: 1, maximum: 10 } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const ref = str(a, "person", false);
      const pid = ref ? (await person(tx, ref)).id : null;
      return await tx`select * from suggest_introductions(${pid}::uuid, ${a.limit ? Number(a.limit) : 3}::int)`;
    },
  },
  {
    name: "suggest_timothys",
    description: "Possible Timothys for a Paul: same gender, Care Level 7–8 (needs a next step), no Paul yet, younger, with reasons. Claude suggests; the pastor decides and asks.",
    inputSchema: obj({ person: { type: "string" } }, ["person"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      return await tx`
        with me as (select id, gender, birthdate from people where id = ${p.id})
        select l.person_id as id, l.name, array_remove(array[
                 'Care Level ' || l.level,
                 case when x.path_stage is not null then 'path: ' || x.path_stage end,
                 (select 'both in ' || string_agg(g.name, ', ') from group_members g1 join group_members g2 on g2.group_id = g1.group_id and g2.person_id = me.id
                    join groups g on g.id = g1.group_id where g1.person_id = x.id and not g.archived)], null) as reasons
        from care_level_list() l join people x on x.id = l.person_id cross join me
        where l.band = 'next_step' and x.id <> me.id and x.gender is not distinct from me.gender
          and (x.birthdate is null or me.birthdate is null or x.birthdate > me.birthdate)
          and (x.birthdate is null or age_years(x.birthdate) >= 18)
          and not exists (select 1 from mentorships m where m.mentee_id = x.id and m.kind = 'paul_timothy' and m.status in ('proposed','active','paused'))
        order by l.level desc, l.name limit 3`;
    },
  },
  {
    name: "suggest_next_step",
    description: "A plain next step for one person from their path stage, Care Level band, groups and mentoring. Offer it to the pastor; set it with update_person next_step if they agree. Never mention the Care Level or ring to the person.",
    inputSchema: obj({ person: { type: "string" } }, ["person"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const [x] = await tx`
        select pe.path_stage, pe.next_step, l.band,
               exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = pe.id and not g.archived and g.kind <> 'serve_team') as in_group,
               exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = pe.id and not g.archived and g.kind = 'serve_team') as serving,
               exists (select 1 from mentorships m where m.mentee_id = pe.id and m.status = 'active') as has_paul
        from people pe left join care_level_list() l on l.person_id = pe.id where pe.id = ${p.id}`;
      let step: string;
      if (x.band === "care_now" || x.band === "outreach") step = "a call or a coffee from their pastor first; next steps can wait";
      else if (!x.in_group) step = "join a small group (suggest_introductions can find someone to bring them)";
      else if (!x.serving) step = "try a serve team";
      else if (!x.has_paul && x.band === "next_step") step = "a Paul (suggest_mentor)";
      else step = NEXT_STEP[x.path_stage ?? "connect"] ?? NEXT_STEP.connect;
      return { person: p.name, path_stage: x.path_stage, current_next_step: x.next_step, suggestion: step };
    },
  },
];

// ── Church calendar → personal invitations (§10a). Invitations, not announcements:
//    max one event mention per person per week; never needs_care; new guests only to low-barrier events. ──
const AUDIENCES = ["men", "women", "couples", "parents_kids_under_12", "youth", "everyone", "guests", "serving"] as const;
const EVENT_KINDS = ["gathering", "group", "class", "serve", "outreach", "special_service", "social"] as const;
async function eventRef(tx: TransactionSql, ref: string | null) {
  if (!ref) throw new ToolError(`Missing "event".`);
  const rows = UUID.test(ref)
    ? await tx`select id, title, starts_at from church_events where id = ${ref}`
    : await tx`select id, title, starts_at from church_events where not cancelled and starts_at > now() - interval '7 days'
               and lower(title) like ${"%" + ref.toLowerCase() + "%"} order by starts_at limit 5`;
  if (!rows.length) throw new ToolError(`No event found for "${ref}". Try list_events.`);
  if (rows.length > 1 && !UUID.test(ref)) {
    const exact = rows.filter((r) => r.title.toLowerCase() === ref.toLowerCase());
    if (exact.length !== 1 && new Set(rows.map((r) => r.title.toLowerCase())).size > 1) {
      throw new ToolError(`"${ref}" matches: ${rows.map((r) => `${r.title} ${String(r.starts_at).slice(0, 16)} (${r.id})`).join("; ")}. Use the id.`);
    }
  }
  return rows[0] as { id: string; title: string; starts_at: string };
}
const eventTools: Tool[] = [
  {
    name: "set_calendar_feed",
    description: "Admin only. Save the church calendar's public iCal URL (PCO Calendar, Google Calendar or the website feed). Then call sync_calendar.",
    inputSchema: obj({ url: { type: "string" } }, ["url"]),
    runSystem: async (sql, a, c) => {
      const url = str(a, "url")!.trim().replace(/^webcal:/i, "https:");
      if (!/^https:\/\//i.test(url)) throw new ToolError("The feed must be an https:// (or webcal://) iCal URL.");
      await sql`update churches set calendar_ical_url = ${url} where id = ${c.churchId}`;
      return { saved: true };
    },
  },
  {
    name: "sync_calendar",
    description: "Admin only. Pull the church calendar (next 120 days) into Freeway Care. Keeps tags, audience and boosts already set; events removed from the feed are marked cancelled. Returns new untagged events: tag each with tag_event (audience + kind) so invites go to the right people.",
    inputSchema: obj({}),
    runSystem: async (sql, _a, c, deps) => {
      const [ch] = await sql`select calendar_ical_url, timezone from churches where id = ${c.churchId}`;
      if (!ch?.calendar_ical_url) throw new ToolError("No calendar feed yet. Ask the admin for the iCal URL, then set_calendar_feed.");
      const get = deps.calFetch ?? (async (u: string) => {
        const r = await fetch(u, { headers: { accept: "text/calendar" } });
        if (!r.ok) throw new ToolError(`The calendar feed answered ${r.status}.`);
        return await r.text();
      });
      const text = await get(ch.calendar_ical_url);
      if (!text.includes("BEGIN:VCALENDAR")) throw new ToolError("That URL didn't return an iCal calendar.");
      const from = new Date(Date.now() - 7 * 86400000), to = new Date(Date.now() + 120 * 86400000);
      const events = parseIcal(text, ch.timezone, from, to);
      let created = 0, updated = 0;
      for (const e of events) {
        const [r] = await sql`
          insert into church_events (church_id, source, source_id, title, starts_at, ends_at, all_day, location, signup_url, cancelled, audience, kind)
          select ${c.churchId}, 'ical', ${e.uid}, ${e.title}, ${e.starts}, ${e.ends}, ${e.allDay}, ${e.location}, ${e.url}, false,
                 coalesce(t.audience, '{}'), t.kind
          from (select 1) one left join lateral (
            select x.audience, x.kind from church_events x
            where x.church_id = ${c.churchId} and lower(x.title) = lower(${e.title})
              and (cardinality(x.audience) > 0 or x.kind is not null)
            order by x.starts_at desc limit 1) t on true
          on conflict (church_id, source, source_id) do update set title = excluded.title, starts_at = excluded.starts_at,
            ends_at = excluded.ends_at, all_day = excluded.all_day, location = excluded.location,
            signup_url = coalesce(excluded.signup_url, church_events.signup_url), cancelled = false
          returning (xmax = 0) as inserted`;
        if (r.inserted) created++; else updated++;
      }
      const seen = events.map((e) => e.uid);
      const gone = await sql`update church_events set cancelled = true
        where church_id = ${c.churchId} and source = 'ical' and not cancelled and starts_at > now()
          and not (source_id = any(${seen}::text[])) returning title`;
      const untagged = await sql`select id, title, starts_at from church_events
        where church_id = ${c.churchId} and not cancelled and starts_at > now() and audience = '{}' and kind is null
        order by starts_at limit 40`;
      return { events_in_feed: events.length, created, updated, cancelled: gone.length, untagged };
    },
  },
  {
    name: "list_events",
    description: "Upcoming church events (default next 30 days) with audience, kind, boost, how many are registered, and how many the pastor has personally invited.",
    inputSchema: obj({ days: { type: "integer", minimum: 1, maximum: 180 }, include_past_days: { type: "integer", minimum: 0, maximum: 30 } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => await tx`
      select e.id, e.title, e.starts_at, e.location, e.audience, e.kind, e.invite_priority as boost, e.signup_url,
             (select count(*)::int from event_registrations r where r.event_id = e.id and r.status <> 'no_show') as registered,
             (select count(*)::int from event_invites i where i.event_id = e.id and i.pastor_id = auth.uid()) as my_invites
      from church_events e
      where not e.cancelled and e.starts_at between now() - make_interval(days => ${a.include_past_days ? Number(a.include_past_days) : 0})
                                              and now() + make_interval(days => ${a.days ? Number(a.days) : 30})
      order by e.starts_at`,
  },
  {
    name: "tag_event",
    description: "Admin only. Set who an event is for (audience) and what kind it is. Audience: men, women, couples, parents_kids_under_12, youth (their parents get invited), everyone, guests, serving. Recurring events: by default every event with the same title is tagged too (past and future), and new ones from the calendar inherit it. Pass only_this: true to tag one date.",
    inputSchema: obj({ event: { type: "string" }, audience: { type: "array", items: { type: "string", enum: [...AUDIENCES] } },
                       kind: { type: "string", enum: [...EVENT_KINDS] }, only_this: { type: "boolean" } }, ["event"]),
    run: async (tx, a, c) => {
      if (c.role !== "admin") throw new ToolError("Only the admin tags events.");
      const e = await eventRef(tx, str(a, "event"));
      const aud = ((a.audience as string[] | undefined) ?? []).filter((x) => (AUDIENCES as readonly string[]).includes(x));
      const kind = oneOf(a, "kind", EVENT_KINDS, false);
      const all = a.only_this !== true;
      const rows = await tx`update church_events set audience = case when ${a.audience !== undefined} then ${aud}::text[] else audience end,
                             kind = coalesce(${kind}, kind)
                           where id = ${e.id} or (${all} and church_id = (select church_id from church_events where id = ${e.id})
                                                  and lower(title) = lower(${e.title}))
                           returning id, title, audience, kind`;
      const r = rows.find((x) => x.id === e.id) ?? rows[0];
      return { ...r, events_tagged: rows.length };
    },
  },
  {
    name: "boost_event",
    description: "Admin only. Push an event into personal invites: level 1–3 (0 clears). Boosted events show up as event angles in daily picks over the 10 days before. When picking the day's 3 people, give at most 1 extra event-driven pick per pastor per day.",
    inputSchema: obj({ event: { type: "string" }, level: { type: "integer", minimum: 0, maximum: 3 } }, ["event", "level"]),
    run: async (tx, a, c) => {
      if (c.role !== "admin") throw new ToolError("Only the admin boosts events.");
      const e = await eventRef(tx, str(a, "event"));
      const [r] = await tx`update church_events set invite_priority = ${Number(a.level)} where id = ${e.id} returning id, title, invite_priority as boost`;
      return r;
    },
  },
  {
    name: "who_should_i_invite",
    description: "Best-fit adults to personally invite to an event, with reasons: audience fit, next-step match, hasn't been to one. Skips anyone registered, anyone who had an event mention in the last 7 days, anyone flagged needs care, and new guests for anything but low-barrier events. mine_only=true for the pastor's own people. Then draft invites in the pastor's voice (a question, not a flyer), or create_batch_from_event for big moments.",
    inputSchema: obj({ event: { type: "string" }, mine_only: { type: "boolean" }, limit: { type: "integer", minimum: 1, maximum: 80 } }, ["event"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const e = await eventRef(tx, str(a, "event"));
      const people = await tx`select * from who_should_i_invite(${e.id}::uuid, ${a.limit ? Number(a.limit) : 15}::int, ${bool(a, "mine_only")})`;
      return { event: e, people };
    },
  },
  {
    name: "log_event_invite",
    description: "Record that the pastor personally invited people to an event (so nobody gets a second event mention this week). Use after the pastor says they invited someone, or after a pick's opener was an invite.",
    inputSchema: obj({ event: { type: "string" }, people: { type: "array", items: P }, via: { type: "string", enum: ["pick", "manual"] } }, ["event", "people"]),
    run: async (tx, a) => {
      const e = await eventRef(tx, str(a, "event"));
      const { found: ps, unresolved } = await resolveMany(tx, (a.people as string[]) ?? []);
      if (unresolved.length) throw new ToolError(unresolved.join(" "));
      for (const p of ps) await tx`insert into event_invites (event_id, person_id, via) values (${e.id}, ${p.id}, ${oneOf(a, "via", ["pick", "manual"], false) ?? "manual"})`;
      return { event: e.title, invited: ps.map((p) => p.name) };
    },
  },
  {
    name: "mark_event_attendance",
    description: "Record who registered for, attended, or didn't show at an event. Attended → a 'how'd you like it?' follow-up next day; no-show → a gentle 'missed you' a few days later (event_followups).",
    inputSchema: obj({ event: { type: "string" }, people: { type: "array", items: P }, status: { type: "string", enum: ["registered", "attended", "no_show"] } }, ["event", "people", "status"]),
    run: async (tx, a) => {
      const e = await eventRef(tx, str(a, "event"));
      const st = oneOf(a, "status", ["registered", "attended", "no_show"])!;
      const { found: ps, unresolved } = await resolveMany(tx, (a.people as string[]) ?? []);
      if (unresolved.length) throw new ToolError(unresolved.join(" "));
      for (const p of ps) await tx`insert into event_registrations (event_id, person_id, status) values (${e.id}, ${p.id}, ${st})
                                  on conflict (event_id, person_id) do update set status = excluded.status`;
      return { event: e.title, status: st, people: ps.map((p) => p.name) };
    },
  },
  {
    name: "event_followups",
    description: "The pastor's people to follow up after an event: how_was_it (attended, next day) or missed_you (registered, didn't come, a few days later). Skips anyone already talked to since. Suggest a short opener in the pastor's voice; never guilt.",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => await tx`select * from event_followups()`,
  },
  {
    name: "event_angle",
    description: "For one person (e.g. a daily pick): the best upcoming event (3–14 days out) that fits them and why, or nothing if they had an event mention this week or need care. Use it to make an opener an invite in the pastor's voice ('you coming saturday morning? save you a seat'), then log_event_invite.",
    inputSchema: obj({ person: P }, ["person"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      return (await tx`select * from event_angle(${p.id}::uuid)`)[0] ?? { none: `No event angle for ${p.name} right now.` };
    },
  },
  {
    name: "create_batch_from_event",
    description: "Admin only. For big moments (Christmas Eve, Easter, Marriage Night): start a batch for the event and return the best-fit people (up to 80). Then add_drafts with personal invites (varied, in each pastor's voice), then finish_drafting. Invites are logged when each draft is actually sent.",
    inputSchema: obj({ event: { type: "string" }, limit: { type: "integer", minimum: 1, maximum: 80 } }, ["event"]),
    run: async (tx, a, c) => {
      if (c.role !== "admin") throw new ToolError("Batches are for the admin pastor.");
      const e = await eventRef(tx, str(a, "event"));
      const [b] = await tx`insert into batches (name, occasion) values (${e.title + " invites"}, ${"event:" + e.id}) returning id, name, status`;
      const people = await tx`select * from who_should_i_invite(${e.id}::uuid, ${a.limit ? Number(a.limit) : 80}::int, false)`;
      return { batch: b, event: e, people };
    },
  },
];

// ── Care for the pastor (My circle) and the church caring (care tasks). §10d.1–2 ──
const RELATIONS = ["accountability", "mentor", "pastor_friend", "counselor", "friend", "other"] as const;
const TASK_KINDS = ["meal_train", "hospital_visit", "ride", "moving", "yard", "card", "call", "other"] as const;
const SKILLS = ["meals", "visits", "rides", "moving", "yard", "cards", "calls", "childcare", "repairs"] as const;
async function circleRef(tx: TransactionSql, ref: string | null) {
  if (!ref) throw new ToolError(`Missing "name".`);
  const rows = UUID.test(ref) ? await tx`select id, name from my_circle where id = ${ref}`
    : await tx`select id, name from my_circle where lower(name) like ${"%" + ref.toLowerCase() + "%"}`;
  if (rows.length !== 1) throw new ToolError(rows.length ? `"${ref}" matches ${rows.map((r) => r.name).join(", ")}.` : `No one called "${ref}" in your circle.`);
  return rows[0] as { id: string; name: string };
}
async function taskRef(tx: TransactionSql, ref: string | null) {
  if (!ref) throw new ToolError(`Missing "task".`);
  const rows = UUID.test(ref) ? await tx`select id, title, person_id from care_tasks where id = ${ref}`
    : await tx`select id, title, person_id from care_tasks where status in ('open','filled') and lower(title) like ${"%" + ref.toLowerCase() + "%"}`;
  if (rows.length !== 1) throw new ToolError(rows.length ? `"${ref}" matches several tasks: ${rows.map((r) => `${r.title} (${r.id})`).join("; ")}.` : `No open care task like "${ref}". Use list_care_tasks.`);
  return rows[0] as { id: string; title: string; person_id: string };
}
const circleTools: Tool[] = [
  {
    name: "my_circle",
    description: "The pastor's own private circle (accountability partner, mentors, pastor friends, counselor) and their own rhythms (date night, day off kept, retreat days), with what's due. Only this pastor can see it. Gentle, never streaks.",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => ({
      due: await tx`select * from my_circle_today()`,
      circle: await tx`select id, name, relation, rhythm_days, last_contact_at from my_circle order by name`,
      rhythms: await tx`select id, label, every_days, last_done_on from my_rhythms order by label`,
    }),
  },
  {
    name: "add_to_my_circle",
    description: "Add someone to the pastor's private circle. Not a congregant record; never shared.",
    inputSchema: obj({ name: { type: "string" }, relation: { type: "string", enum: [...RELATIONS] }, rhythm_days: { type: "integer", minimum: 3, maximum: 180 }, phone: { type: "string" } }, ["name"]),
    run: async (tx, a) => (await tx`insert into my_circle (name, relation, rhythm_days, phone_e164)
      values (${str(a, "name")}, ${oneOf(a, "relation", RELATIONS, false) ?? "friend"}, ${a.rhythm_days ? Number(a.rhythm_days) : 30}, ${str(a, "phone", false)})
      returning id, name, relation, rhythm_days`)[0],
  },
  {
    name: "log_circle_contact",
    description: "The pastor talked with someone in their circle. asked_about_me=true if they asked how the pastor is doing (resets the 30-day prompt).",
    inputSchema: obj({ name: { type: "string" }, asked_about_me: { type: "boolean" } }, ["name"]),
    run: async (tx, a) => {
      const c = await circleRef(tx, str(a, "name"));
      await tx`update my_circle set last_contact_at = now() where id = ${c.id}`;
      if (bool(a, "asked_about_me")) await tx`insert into asked_about_me (circle_id) values (${c.id})`;
      return { logged: c.name };
    },
  },
  {
    name: "someone_asked_about_me",
    description: "Someone (anyone) asked how the pastor is really doing. Resets the 30-day 'when did someone last ask?' prompt.",
    inputSchema: obj({}),
    run: async (tx) => { await tx`insert into asked_about_me default values`; return { noted: true }; },
  },
  {
    name: "my_rhythm",
    description: "Add one of the pastor's own rhythms (label + every N days), or log that it happened (done=true).",
    inputSchema: obj({ label: { type: "string" }, every_days: { type: "integer", minimum: 1, maximum: 365 }, done: { type: "boolean" } }, ["label"]),
    run: async (tx, a) => {
      const label = str(a, "label")!;
      const [ex] = await tx`select id from my_rhythms where lower(label) = lower(${label})`;
      if (bool(a, "done")) {
        if (!ex) throw new ToolError(`No rhythm called "${label}". Add it first with every_days.`);
        return (await tx`update my_rhythms set last_done_on = current_date where id = ${ex.id} returning label, last_done_on`)[0];
      }
      if (ex) return (await tx`update my_rhythms set every_days = ${a.every_days ? Number(a.every_days) : 7} where id = ${ex.id} returning label, every_days`)[0];
      return (await tx`insert into my_rhythms (label, every_days) values (${label}, ${a.every_days ? Number(a.every_days) : 7}) returning label, every_days`)[0];
    },
  },
  {
    name: "set_care_volunteer",
    description: "Mark a member as willing to help with care tasks, with what they'll do (meals, visits, rides, moving, yard, cards, calls, childcare, repairs). willing=false removes them. Adults only.",
    inputSchema: obj({ person: P, willing: { type: "boolean" }, skills: { type: "array", items: { type: "string", enum: [...SKILLS] } } }, ["person", "willing"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const skills = ((a.skills as string[] | undefined) ?? []).filter((x) => (SKILLS as readonly string[]).includes(x));
      const [r] = await tx`update people set care_volunteer = ${bool(a, "willing")}, volunteer_skills = ${skills}::text[]
                           where id = ${p.id} and (birthdate is null or age_years(birthdate) >= 18) returning id`;
      if (!r) throw new ToolError(`${p.name} can't be a care volunteer (under 18, or not found).`);
      return { person: p.name, willing: bool(a, "willing"), skills };
    },
  },
  {
    name: "create_care_task",
    description: "Turn a need into a care task: meal_train (give dates), hospital_visit, ride, moving, yard, card, call, other. details = only what the family chose to share (dietary notes, drop-off time); volunteers see it. address only if the family OK'd sharing it. Never put prayer, pressure points, notes or ratings in a task.",
    inputSchema: obj({ person: P, kind: { type: "string", enum: [...TASK_KINDS] }, title: { type: "string" }, details: { type: "string" },
                       address: { type: "string" }, dates: { type: "array", items: { type: "string" }, description: "YYYY-MM-DD, one per slot" } }, ["person", "kind", "title", "dates"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const dates = ((a.dates as string[] | undefined) ?? []).filter((d) => DATE.test(d));
      if (!dates.length) throw new ToolError("Give at least one date (YYYY-MM-DD).");
      const [t] = await tx`insert into care_tasks (person_id, kind, title, details, address)
        values (${p.id}, ${oneOf(a, "kind", TASK_KINDS)}, ${str(a, "title")}, ${str(a, "details", false)}, ${str(a, "address", false)}) returning id, title`;
      for (const d of dates) await tx`insert into care_task_slots (task_id, slot_date) values (${t.id}, ${d})`;
      return { ...t, for: p.name, slots: dates };
    },
  },
  {
    name: "list_care_tasks",
    description: "Open care tasks with each slot's date, volunteer and status (open, asked, yes, no, done).",
    inputSchema: obj({ include_done: { type: "boolean" } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => await tx`
      select t.id, t.title, t.kind, t.status, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name) as for_person,
             (select json_agg(json_build_object('slot_id', s.id, 'date', s.slot_date, 'status', s.status,
                       'volunteer', concat_ws(' ', coalesce(v.nickname, v.first_name), v.last_name)) order by s.slot_date)
                from care_task_slots s left join people v on v.id = s.volunteer_id where s.task_id = t.id) as slots
      from care_tasks t join people p on p.id = t.person_id
      where ${bool(a, "include_done")} or t.status in ('open','filled') order by t.created_at desc`,
  },
  {
    name: "suggest_volunteers",
    description: "Who could help with a care task: willing adults with the matching skill, not the family itself, fewest recent asks first. Then draft a short personal ask for the pastor to send ('Could you take a meal to the Hendersons Thursday? Reply YES') and record it with update_care_slot status asked.",
    inputSchema: obj({ task: { type: "string" } }, ["task"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const t = await taskRef(tx, str(a, "task"));
      return { task: t.title, people: await tx`select person_id, name, reasons from suggest_volunteers(${t.id}::uuid)` };
    },
  },
  {
    name: "update_care_slot",
    description: "Record a volunteer on a care-task slot and where it stands: asked (pastor sent the ask), yes, no, done. The task becomes filled when every slot has a yes, and done when every slot is done.",
    inputSchema: obj({ slot_id: { type: "string" }, volunteer: P, status: { type: "string", enum: ["open", "asked", "yes", "no", "done"] } }, ["slot_id", "status"]),
    run: async (tx, a) => {
      const vol = str(a, "volunteer", false);
      const v = vol ? await person(tx, vol) : null;
      const [r] = await tx`update care_task_slots set status = ${oneOf(a, "status", ["open", "asked", "yes", "no", "done"])},
                             volunteer_id = coalesce(${v?.id ?? null}::uuid, volunteer_id)
                           where id = ${str(a, "slot_id")} returning id, slot_date, status`;
      if (!r) throw new ToolError("No such slot. Use list_care_tasks.");
      return { ...r, volunteer: v?.name };
    },
  },
];

// ── Prayer team, meetings, milestones (§10d.3–5) ──
const MEETING_KINDS = ["coffee", "at_church", "home_visit", "meal", "hospital", "other"] as const;
const prayerTeamTools: Tool[] = [
  {
    name: "add_prayer_team_member",
    description: "Admin only. Add a trusted member to the prayer team (not an app user). They only ever get shared requests and praise reports. Pass person (name or id from the directory) to copy their phone and email from Planning Center; phone/email given here win. If a team entry with this name (or the person's name) already exists, it is updated instead of duplicated, so this also fixes an entry added without contact info.",
    inputSchema: obj({ name: { type: "string", description: "Name on the team list; defaults to the person's name" }, person: P,
                       phone: { type: "string" }, email: { type: "string" } }),
    run: async (tx, a, c) => {
      if (c.role !== "admin") throw new ToolError("Only the admin manages the prayer team.");
      let name = str(a, "name", false), phone = str(a, "phone", false), email = str(a, "email", false);
      let personName: string | null = null;
      if (str(a, "person", false)) {
        const p = await person(tx, str(a, "person"));
        const [d] = await tx`select phone_e164, email from people where id = ${p.id}`;
        personName = p.name; phone ??= d?.phone_e164 ?? null; email ??= d?.email ?? null;
      }
      if (!name && !personName) throw new ToolError(`Give a name or a person.`);
      const names = [name, personName].filter((x): x is string => !!x).map((x) => x.toLowerCase());
      const [hit] = await tx`select id from prayer_team where lower(name) = any(${names}) order by created_at limit 1`;
      const row = hit
        ? (await tx`update prayer_team set name = ${personName ?? name}, phone_e164 = coalesce(${phone}, phone_e164),
              email = coalesce(${email}, email), active = true where id = ${hit.id} returning id, name, phone_e164, email`)[0]
        : (await tx`insert into prayer_team (name, phone_e164, email) values (${personName ?? name}, ${phone}, ${email})
              returning id, name, phone_e164, email`)[0];
      return { id: row.id, name: row.name, updated_existing: !!hit, has_phone: !!row.phone_e164, has_email: !!row.email,
               ...(row.phone_e164 || row.email ? {} : { note: "No phone or email on file. They can't receive shares until one is added." }) };
    },
  },
  {
    name: "share_with_prayer_team",
    description: "Share one of the pastor's prayer requests (or a praise report once answered) with the prayer team. ONLY after the pastor confirms the person said yes this time (permission_confirmed=true). privacy: name_request (full name + request), first_name, or anonymous (minors are always anonymous). wording optionally softens the request. Returns the exact text and the team's phones/emails: the pastor sends it; Claude never does.",
    inputSchema: obj({ prayer_id: { type: "string" }, privacy: { type: "string", enum: ["name_request", "first_name", "anonymous"] },
                       permission_confirmed: { type: "boolean" }, kind: { type: "string", enum: ["request", "praise"] }, wording: { type: "string" } },
                     ["prayer_id", "privacy", "permission_confirmed"]),
    run: async (tx, a) => {
      if (!bool(a, "permission_confirmed")) throw new ToolError("Ask the pastor to check with the person first. Sharing needs their OK every time.");
      const [r] = await tx`select * from share_prayer(${str(a, "prayer_id")}::uuid, ${oneOf(a, "privacy", ["name_request", "first_name", "anonymous"])},
                            true, ${oneOf(a, "kind", ["request", "praise"], false) ?? "request"}, ${str(a, "wording", false)})`;
      return r;
    },
  },
  {
    name: "prayer_team_digest",
    description: "This week's prayer-team shares (the pastor's), as one text for a weekly email digest, plus answered prayers that were shared and still need a praise report.",
    inputSchema: obj({}),
    annotations: { readOnlyHint: true },
    run: async (tx) => ({ digest: (await tx`select prayer_digest() as d`)[0].d, praise_reports_due: await tx`select * from praise_reports_due()` }),
  },
  {
    name: "log_meeting",
    description: "Log a meeting the pastor had (or has planned) with someone: coffee, at_church, home_visit, meal, hospital, other. Logged, never booked: never send booking links. A past meeting counts as an in-person conversation. planned=true with a future when for one on the calendar. Then offer a quick note about how it went.",
    inputSchema: obj({ person: P, kind: { type: "string", enum: [...MEETING_KINDS] }, place: { type: "string" },
                       when: { type: "string", description: "ISO date or date-time; default now" }, planned: { type: "boolean" } }, ["person", "kind"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const when = str(a, "when", false);
      if (when && isNaN(Date.parse(when))) throw new ToolError("when must be a date (YYYY-MM-DD) or date-time.");
      const [m] = await tx`insert into meetings (person_id, kind, place, met_at, planned, source)
        values (${p.id}, ${oneOf(a, "kind", MEETING_KINDS)}, ${str(a, "place", false)}, coalesce(${when}::timestamptz, now()), ${bool(a, "planned")}, 'claude')
        returning id, kind, met_at, planned`;
      return { ...m, person: p.name };
    },
  },
  {
    name: "milestones_upcoming",
    description: "Spiritual anniversaries in the next N days (default 14) for the pastor's people: came to faith, baptized, joined, first visit, first served, started with their Paul. Suggest a short opener in the pastor's voice ('a year ago today you got baptized — still think about that day'). all=true (admin) for everyone.",
    inputSchema: obj({ days: { type: "integer", minimum: 1, maximum: 60 }, all: { type: "boolean" } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => await tx`select * from milestones_upcoming(${a.days ? Number(a.days) : 14}::int, ${bool(a, "all")})`,
  },
];


// ── Whole-church comms rhythm (§10c). Claude drafts; Roy sends the email from PCO People. ──
function monday(d: string | null): string {
  const t = d ? new Date(d + "T12:00:00Z") : new Date();
  const dow = (t.getUTCDay() + 6) % 7;
  t.setUTCDate(t.getUTCDate() - dow);
  return t.toISOString().slice(0, 10);
}
async function commsWeek(tx: TransactionSql, wk: string, set: Record<string, unknown>) {
  const cols = Object.keys(set);
  await tx`insert into comms_weeks (week_of) values (${wk}) on conflict (church_id, week_of) do nothing`;
  if (cols.length) await tx`update comms_weeks set ${tx(set, ...cols)} where week_of = ${wk}`;
  return (await tx`select week_of, big_message_angle, stage_line, email_theme, email_subject, email_body_md, email_kind, email_status,
                    broadcast_text, priority_event_id, notes from comms_weeks where week_of = ${wk}`)[0];
}
const adminOnly = (c: Caller) => { if (c.role !== "admin") throw new ToolError("The comms plan is the admin pastor's."); };
const WEEK = { type: "string", description: "Any day in the week (YYYY-MM-DD); default this week" };

const commsTools: Tool[] = [
  {
    name: "set_big_message",
    description: "Set the month's one big message (usually the push or sermon series). Every channel carries it for four weeks; everything else gets a calendar link.",
    inputSchema: obj({ month: { type: "string", description: "YYYY-MM-DD, any day in the month" }, message: { type: "string" }, series: { type: "string" } }, ["month", "message"]),
    run: async (tx, a, c) => {
      adminOnly(c);
      const m = date(a, "month", true)!.slice(0, 8) + "01";
      await tx`insert into comms_months (month, big_message, series) values (${m}, ${str(a, "message")}, ${str(a, "series", false)})
               on conflict (church_id, month) do update set big_message = excluded.big_message, series = excluded.series`;
      return { month: m, big_message: str(a, "message") };
    },
  },
  {
    name: "get_comms_week",
    description: "This week's comms plan (stage line, email, broadcast, priority event) plus the data to plan it: big message and which week of it, events in the next 14 days with invite priority, last 4 weeks' emails with open/click rates, story-led vs event-led open rates, counts to celebrate. Monday: build the plan from this, then plan_comms_week.",
    inputSchema: obj({ week: WEEK }), annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const wk = monday(date(a, "week"));
      const [plan] = await tx`select week_of, big_message_angle, stage_line, email_theme, email_subject, email_body_md, email_kind, email_status,
                                     broadcast_text, priority_event_id, notes from comms_weeks where week_of = ${wk}`;
      return { plan: plan ?? null, data: (await tx`select comms_plan_data(${wk}::date) as d`)[0].d };
    },
  },
  {
    name: "plan_comms_week",
    description: "Save the Monday plan: this week's big-message angle, the email theme, the one priority event for personal invites, an optional church-wide text (sent from the church text service, not this app), and private notes for Roy (what's working in email). Stage line and email have their own tools.",
    inputSchema: obj({ week: WEEK, big_message_angle: { type: "string" }, email_theme: { type: "string" }, priority_event: { type: "string", description: "Event title or id" },
                       broadcast_text: { type: "string" }, notes: { type: "string" } }, ["big_message_angle"]),
    run: async (tx, a, c) => {
      adminOnly(c);
      const set: Record<string, unknown> = { big_message_angle: str(a, "big_message_angle") };
      for (const k of ["email_theme", "broadcast_text", "notes"]) if (a[k] !== undefined) set[k] = str(a, k, false);
      if (a.priority_event) set.priority_event_id = (await eventRef(tx, str(a, "priority_event"))).id;
      return await commsWeek(tx, monday(date(a, "week")), set);
    },
  },
  {
    name: "draft_email",
    description: "Save the Thursday email draft in Roy's voice: 150–250 words, a pastoral note with one story (testimony_candidates or a counted celebration; a named story only if testimony-OK), one next step, and {calendar} where the calendar link goes. Subject = the one specific thing, never 'Freeway Weekly'. Never an event list. Roy edits, pastes into PCO People, and sends.",
    inputSchema: obj({ week: WEEK, subject: { type: "string" }, body_md: { type: "string" }, kind: { type: "string", enum: ["story", "event", "mixed"] } }, ["subject", "body_md", "kind"]),
    run: async (tx, a, c) => {
      adminOnly(c);
      const subject = str(a, "subject")!, body = str(a, "body_md")!;
      const banned = await tx`select phrase, is_regex, scope from banned_phrases where scope = 'all'` as unknown as Banned[];
      const v = [...checkEmail(subject, body),
        ...banned.filter((b) => b.is_regex ? new RegExp(b.phrase, "i").test(body) : body.toLowerCase().includes(b.phrase.toLowerCase())).map((b) => `uses "${b.phrase}"`)];
      if (v.length) throw new ToolError(`Rewrite (nothing was saved): ${v.join(" | ")}`);
      const w = await commsWeek(tx, monday(date(a, "week")), { email_subject: subject, email_body_md: body, email_kind: oneOf(a, "kind", ["story", "event", "mixed"]) });
      return { saved: true, week_of: w.week_of, next: "Roy reviews in the app (This week → Email), pastes into PCO People, schedules Thursday." };
    },
  },
  {
    name: "draft_stage_line",
    description: "Saturday: the one sentence for Sunday's stage plus one action (\"If you want to be part of Breakthrough Month, you'll get a text from me this week, just reply\"). The big message, or something happening this Sunday or needing action this week. Never a list.",
    inputSchema: obj({ week: WEEK, line: { type: "string" } }, ["line"]),
    run: async (tx, a, c) => {
      adminOnly(c);
      const line = str(a, "line")!;
      const v = checkStageLine(line);
      if (v.length) throw new ToolError(`Rewrite: ${v.join(" | ")}`);
      return await commsWeek(tx, monday(date(a, "week")), { stage_line: line });
    },
  },
  {
    name: "testimony_candidates",
    description: "Answered prayers marked testimony-OK that you can see, for the email or stage. Only these may be told with a name. Reading them is audited.",
    inputSchema: obj({ from: { type: "string" }, to: { type: "string" } }), annotations: { readOnlyHint: true },
    run: async (tx, a) => tx`select name, request, how_god_provided, answered_on from testimony_candidates(${date(a, "from") ?? null}::date, ${date(a, "to") ?? null}::date)`,
  },
  {
    name: "broadcast_exclusions",
    description: "Before a church-wide text about an event: people personally invited within 48 hours of it. Personal wins: remove them from the broadcast list in the church text service.",
    inputSchema: obj({ event: { type: "string" }, at: { type: "string", description: "When the broadcast goes out (ISO time); default now" } }, ["event"]),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const e = await eventRef(tx, str(a, "event"));
      const at = str(a, "at", false);
      return { event: e.title, remove_from_broadcast: await tx`select name, phone, why from broadcast_exclusions(${e.id}, ${at ?? new Date().toISOString()}::timestamptz)` };
    },
  },
  {
    name: "record_email_stats",
    description: "Monthly: enter a week's email numbers from PCO People (recipients, opens, clicks) so the Monday plan can compare story-led and event-led weeks.",
    inputSchema: obj({ week: WEEK, recipients: { type: "integer" }, opens: { type: "integer" }, clicks: { type: "integer" } }, ["week", "recipients", "opens"]),
    run: async (tx, a, c) => {
      adminOnly(c);
      const n = (k: string) => (a[k] === undefined ? null : Math.max(0, Math.floor(Number(a[k]))));
      const w = await commsWeek(tx, monday(date(a, "week")), { email_recipients: n("recipients"), email_opens: n("opens"), email_clicks: n("clicks") });
      return { week_of: w.week_of, saved: true };
    },
  },
];

// ── Pushes (§10b): one ask of every person, as personal conversations, filed back into their profile ──
async function pushRef(tx: TransactionSql, ref: string | null) {
  if (!ref) throw new ToolError(`Missing "push".`);
  const rows = UUID.test(ref) ? await tx`select id, name, status, response_kind, money_topic, starts_on from pushes where id = ${ref}`
    : await tx`select id, name, status, response_kind, money_topic, starts_on from pushes where lower(name) like ${"%" + ref.toLowerCase() + "%"} or slug = ${ref}
               order by created_at desc`;
  if (rows.length !== 1) throw new ToolError(rows.length ? `"${ref}" matches ${rows.map((r) => r.name).join(", ")}.` : `No push "${ref}".`);
  return rows[0];
}
const FORM_ITEM = obj({ id: { type: "string" }, type: { type: "string", enum: ["text", "choice", "scale", "prayer"] }, label: { type: "string" },
                        options: { type: "array", items: { type: "string" } } }, ["id", "type", "label"]);

const pushTools: Tool[] = [
  {
    name: "create_push",
    description: "Plan a push (admin): name, dates, audience, the ask in plain words, response kind, optional built-in page questions, follow-up rule. Stays 'planning' until launch_push. Propose it to the pastor and confirm before creating. Money topics: set money_topic (no amounts ever, only close/regular people).",
    inputSchema: obj({ name: { type: "string" }, slug: { type: "string", description: "short-url-name" }, starts_on: { type: "string" }, ends_on: { type: "string" },
      audience: { type: "array", items: { type: "string", enum: ["adults", "teens", "attended", "close_regular"] } }, ask: { type: "string" },
      response_kind: { type: "string", enum: ["assessment", "prayer", "commitment", "signup", "reflection"] }, response_url: { type: "string" },
      form: { type: "array", items: FORM_ITEM }, sermon_series: { type: "string" }, money_topic: { type: "boolean" },
      followup_rule: obj({ after_response_days: { type: "integer" }, then_every_days: { type: "integer" }, after_close_every_days: { type: "integer" } }),
      priority: { type: "integer" } }, ["name", "slug", "starts_on", "ends_on", "ask", "response_kind"]),
    run: async (tx, a, c) => {
      if (c.role !== "admin") throw new ToolError("Pushes are planned by the admin pastor.");
      const [p] = await tx`insert into pushes (name, slug, starts_on, ends_on, audience, ask, response_kind, response_url, form, sermon_series, money_topic, followup_rule, priority)
        values (${str(a, "name")}, ${str(a, "slug")}, ${date(a, "starts_on", true)}, ${date(a, "ends_on", true)}, ${(a.audience as string[] | undefined) ?? ["adults"]},
                ${str(a, "ask")}, ${oneOf(a, "response_kind", ["assessment", "prayer", "commitment", "signup", "reflection"])}, ${str(a, "response_url", false)},
                ${tx.json((a.form ?? []) as never)}, ${str(a, "sermon_series", false)}, ${bool(a, "money_topic")},
                ${tx.json((a.followup_rule ?? { after_response_days: 3, then_every_days: 7, after_close_every_days: 30 }) as never)}, ${Number(a.priority ?? 0)})
        returning id, name, status`;
      return p;
    },
  },
  {
    name: "update_push",
    description: "Change a planning or live push: ask, dates, form, follow-up rule, priority. Or move it to 'closing' on its last week.",
    inputSchema: obj({ push: { type: "string" }, ask: { type: "string" }, ends_on: { type: "string" }, form: { type: "array", items: FORM_ITEM },
      followup_rule: obj({ after_response_days: { type: "integer" }, then_every_days: { type: "integer" }, after_close_every_days: { type: "integer" } }),
      priority: { type: "integer" }, status: { type: "string", enum: ["planning", "live", "closing"] } }, ["push"]),
    run: async (tx, a, c) => {
      if (c.role !== "admin") throw new ToolError("Admin only.");
      const p = await pushRef(tx, str(a, "push"));
      const set: Record<string, unknown> = {};
      if (a.ask) set.ask = str(a, "ask"); if (a.ends_on) set.ends_on = date(a, "ends_on");
      if (a.form) set.form = tx.json(a.form as never); if (a.followup_rule) set.followup_rule = tx.json(a.followup_rule as never);
      if (a.priority !== undefined) set.priority = Number(a.priority); if (a.status) set.status = a.status;
      if (!Object.keys(set).length) throw new ToolError("Nothing to change.");
      await tx`update pushes set ${tx(set, ...Object.keys(set))} where id = ${p.id}`;
      return { push: p.name, changed: Object.keys(set) };
    },
  },
  {
    name: "launch_push",
    description: "Launch Sunday (admin): makes it live, enrolls everyone in the audience (never needs-care people), and opens the launch batch. Then write one personal text per person, a question not an announcement, put {link} where their personal response link goes, add_drafts to the batch, finish_drafting. Teens 16–17 only through teen+parent threads.",
    inputSchema: obj({ push: { type: "string" }, allow_overlap: { type: "boolean" } }, ["push"]),
    run: async (tx, a, c) => {
      if (c.role !== "admin") throw new ToolError("Admin only.");
      const p = await pushRef(tx, str(a, "push"));
      const [r] = await tx`select * from launch_push(${p.id}, ${bool(a, "allow_overlap")})`;
      const people = await tx`select concat_ws(' ', coalesce(x.nickname, x.first_name), x.last_name) as name, x.closeness, a.teen
                              from push_audience(${p.id}) a join people x on x.id = a.person_id order by x.first_name`;
      const [b] = await tx`select name from batches where id = ${r.batch_id}`;
      return { batch: b.name, audience: r.audience, people, next: "add_drafts to this batch (use {link}), then finish_drafting." };
    },
  },
  {
    name: "push_status",
    description: "Participation by status, and your people with theirs (names only to pastors; the app shows no percentages).",
    inputSchema: obj({ push: { type: "string" } }, ["push"]), annotations: { readOnlyHint: true },
    run: async (tx, a) => (await tx`select push_status(${(await pushRef(tx, str(a, "push"))).id}) as s`)[0].s,
  },
  {
    name: "push_picks",
    description: "People asked but not responded who can get a push angle in today's picks (yours; never needs-care; at most one push or event mention a week). Use at most 1 of the 3 daily picks; regular care first. After using one, call mark_push_mention.",
    inputSchema: obj({}), annotations: { readOnlyHint: true },
    run: async (tx) => tx`select name, push, ask, days_since_asked from push_pick_candidates(5)`,
  },
  {
    name: "mark_push_mention",
    description: "Record that a pick or text mentioned the push to this person (starts the one-a-week cap).",
    inputSchema: obj({ push: { type: "string" }, person: P }, ["push", "person"]),
    run: async (tx, a) => {
      const p = await pushRef(tx, str(a, "push")); const who = await person(tx, str(a, "person"));
      await tx`select mark_push_mention(${p.id}, ${who.id})`;
      return { ok: true };
    },
  },
  {
    name: "record_push_response",
    description: "File someone's reply to the push where it belongs: prayer → a prayer request with weekly check-back (needs their notes consent); commitment → a commitment with a 14–21 day check-back (money topics: kind generosity, no text, never amounts); reflection → private note; signup → status only. Marks them responded.",
    inputSchema: obj({ push: { type: "string" }, person: P, text: { type: "string", description: "What they said, in their words (not for money topics)" },
                       status: { type: "string", enum: ["responded", "followed_up", "completed", "declined"] } }, ["push", "person"]),
    run: async (tx, a) => {
      const p = await pushRef(tx, str(a, "push")); const who = await person(tx, str(a, "person"));
      const text = str(a, "text", false); let ref: string | null = null;
      const status = oneOf(a, "status", ["responded", "followed_up", "completed", "declined"], false) ?? "responded";
      if (status === "responded" && p.response_kind === "prayer" && text) {
        [{ id: ref }] = await tx`insert into prayer_requests (person_id, request, cadence, check_back_on, push_id)
                                 values (${who.id}, ${text}, 'weekly', current_date + 7, ${p.id}) returning id`;
      } else if (status === "responded" && p.response_kind === "commitment") {
        [{ id: ref }] = await tx`insert into commitments (person_id, push_id, kind, description, check_back_on)
          values (${who.id}, ${p.id}, ${p.money_topic ? "generosity" : "next_step"}, ${p.money_topic ? null : text}, current_date + 14) returning id`;
      } else if (status === "responded" && p.response_kind === "reflection" && text) {
        [{ id: ref }] = await tx`insert into private_notes (person_id, body) values (${who.id}, ${p.name + ": " + text}) returning id`;
      }
      await tx`select mark_push_response(${p.id}, ${who.id}, ${ref}, ${status})`;
      return { person: who.name, status, filed: ref ? p.response_kind : null };
    },
  },
  {
    name: "import_assessment_results",
    description: "Bulk import assessment results for a push (from the assessment tool or CSV): scores, a short summary, suggested path stage and next step. The pastor confirms any path-stage change separately (suggest, don't set).",
    inputSchema: obj({ push: { type: "string" }, rows: { type: "array", items: obj({ person: P, taken_on: { type: "string" }, scores: { type: "object" }, summary: { type: "string" },
      suggested_path_stage: { type: "string", enum: ["guest", "connect", "cultivate", "contribute", "lead"] }, suggested_next_step: { type: "string" } }, ["person"]) } }, ["push", "rows"]),
    run: async (tx, a) => {
      const p = await pushRef(tx, str(a, "push")); const done: string[] = [];
      for (const r of (a.rows as Args[])) {
        const who = await person(tx, str(r, "person"));
        const [{ id }] = await tx`insert into assessment_results (person_id, push_id, taken_on, scores, summary, suggested_path_stage, suggested_next_step)
          values (${who.id}, ${p.id}, ${date(r, "taken_on") ?? new Date().toISOString().slice(0, 10)}, ${tx.json((r.scores ?? {}) as never)}, ${str(r, "summary", false)},
                  ${str(r, "suggested_path_stage", false)}, ${str(r, "suggested_next_step", false)}) returning id`;
        await tx`select mark_push_response(${p.id}, ${who.id}, ${id}, 'responded')`;
        done.push(who.name);
      }
      return { imported: done };
    },
  },
  {
    name: "push_followups",
    description: "Your follow-ups due by each push's rule (e.g. results conversation 3 days after, then weekly; breakthrough prayers monthly after close). After following up, record_push_response with status followed_up.",
    inputSchema: obj({}), annotations: { readOnlyHint: true },
    run: async (tx) => tx`select push, name, status, responded_at, why from push_followups()`,
  },
  {
    name: "push_summary",
    description: "Close-out report: participation, prayers filed/answered, commitments, assessments, testimony-OK stories, and your people who never responded (for a gentle personal follow-up, not a batch).",
    inputSchema: obj({ push: { type: "string" } }, ["push"]), annotations: { readOnlyHint: true },
    run: async (tx, a) => (await tx`select push_summary(${(await pushRef(tx, str(a, "push"))).id}) as s`)[0].s,
  },
  {
    name: "close_push",
    description: "Close a push (admin) and return its summary. Prayers stay open until answered; results stay on profiles.",
    inputSchema: obj({ push: { type: "string" } }, ["push"]),
    run: async (tx, a, c) => {
      if (c.role !== "admin") throw new ToolError("Admin only.");
      const p = await pushRef(tx, str(a, "push"));
      await tx`update pushes set status = 'closed' where id = ${p.id}`;
      return (await tx`select push_summary(${p.id}) as s`)[0].s;
    },
  },
  {
    name: "sermon_next_step",
    description: "Sunday's next step as a one-week push to the people who were there (Monday: draft a personal question per person in a batch, not a reminder). money_topic: only close/regular people, and replies are stored as generosity with no details.",
    inputSchema: obj({ step: { type: "string" }, money_topic: { type: "boolean" }, sunday: { type: "string" } }, ["step"]),
    run: async (tx, a, c) => {
      const [{ id }] = await tx`select create_sermon_step(${str(a, "step")}, ${bool(a, "money_topic")}, ${date(a, "sunday") ?? null}::date) as id`;
      const [{ n }] = await tx`select count(*)::int as n from push_participation where push_id = ${id}`;
      let batch: string | null = null;
      if (c.role === "admin") {
        const occ = "push:" + id;
        const [ex] = await tx`select name from batches where occasion = ${occ} and status in ('draft','review')`;
        batch = ex?.name ?? (await tx`insert into batches (name, occasion) values (${"Next step: " + str(a, "step")!.slice(0, 40)}, ${occ}) returning name`)[0].name;
      }
      const people = await tx`select concat_ws(' ', coalesce(x.nickname, x.first_name), x.last_name) as name from push_participation pp
                              join people x on x.id = pp.person_id where pp.push_id = ${id} order by x.first_name`;
      return { push_id: id, people: people.map((r) => r.name), count: n, batch,
               next: batch ? "Monday: one varied question per person (\"what next step did you land on from sunday?\"), add_drafts to this batch, finish_drafting."
                           : "Roy drafts Monday's batch." };
    },
  },
  {
    name: "set_push_page_url",
    description: "Where the push response page is hosted (https URL ending in /push/). Admin. Until set, {link} can't be used.",
    inputSchema: obj({ url: { type: "string" } }, ["url"]),
    runSystem: async (sql, a, c) => {
      const url = str(a, "url")!;
      if (!/^https:\/\/[^\s]+\/push\/$/.test(url)) throw new ToolError("Use an https URL ending in /push/");
      await sql`update churches set push_page_url = ${url} where id = ${c.churchId}`;
      return { ok: true };
    },
  },
];

// ── Integrations (§10): Google Calendar via Claude's calendar connector, Block Scheduling board, PCO Workflows ──
function meetingKind(title: string): string {
  const t = title.toLowerCase();
  if (/coffee|biggby|starbucks|latte/.test(t)) return "coffee";
  if (/breakfast|lunch|dinner|meal/.test(t)) return "meal";
  if (/hospital|surgery|er\b/.test(t)) return "hospital";
  if (/visit|house|home/.test(t)) return "home_visit";
  if (/church|office/.test(t)) return "at_church";
  return "other";
}

const integrationTools: Tool[] = [
  {
    name: "sync_calendar_meetings",
    description: "Pass the pastor's Google Calendar events (read with the Google Calendar connector, last 2 days and next 7). Events naming one of their people (attendee email, full name, or a unique first name) are logged as meetings: past ones as held (an in-person conversation), future ones as planned (which quiets 'text them' picks until then). Already-synced events are skipped. Ask the pastor the follow-up question for each newly held meeting, e.g. \"How'd coffee with Mark go?\", and offer a quick note.",
    inputSchema: obj({ events: { type: "array", items: obj({ id: { type: "string" }, title: { type: "string" }, start: { type: "string" }, end: { type: "string" },
      location: { type: "string" }, attendees: { type: "array", items: { type: "string" } } }, ["id", "title", "start"]) } }, ["events"]),
    run: async (tx, a) => {
      const held: string[] = [], planned: string[] = [], ambiguous: string[] = []; let unmatched = 0;
      for (const e of (a.events as Args[]) ?? []) {
        const id = str(e, "id")!, title = str(e, "title")!, start = str(e, "start")!, end = str(e, "end", false) ?? start;
        if (isNaN(Date.parse(start))) continue;
        const m = await tx`select person_id, name from match_calendar_people(${title}, ${(e.attendees as string[] | undefined) ?? []})`;
        if (m.length === 0) { unmatched++; continue; }
        if (m.length > 1) { ambiguous.push(`${title} (${m.map((x) => x.name).join(", ")})`); continue; }
        const past = Date.parse(end) <= Date.now();
        const [ex] = await tx`select id, planned from meetings where pastor_id = auth.uid() and calendar_event_id = ${id}`;
        if (ex) {
          if (ex.planned && past) { await tx`update meetings set planned = false, met_at = ${start}::timestamptz where id = ${ex.id}`; held.push(`${m[0].name}: ${title}`); }
          continue;
        }
        await tx`insert into meetings (person_id, kind, place, met_at, planned, source, calendar_event_id)
                 values (${m[0].person_id}, ${meetingKind(title)}, ${str(e, "location", false)}, ${start}::timestamptz, ${!past}, 'calendar', ${id})`;
        (past ? held : planned).push(`${m[0].name}: ${title}`);
      }
      return { held, planned, ambiguous, unmatched_events: unmatched };
    },
  },
  {
    name: "board_items",
    description: "Today's picks and the pastor's promises due in the next 7 days, shaped for the Block Scheduling board (title, notes, dueDate, realm 'church'). Pass them to the board's add_items after checking the board for duplicates. Never put prayer, pressure points, notes, or ratings on the board.",
    inputSchema: obj({}),
    run: async (tx, _a, c) => {
      const today = new Date().toISOString().slice(0, 10);
      const all = await tx`select name, reason, suggest, section from get_today() where name is not null`;
      // Monday's full list is one board item, not twenty.
      const listed = all.filter((r) => r.section === "today");
      const full = listed.length > 5;
      const picks = full ? all.filter((r) => r.section !== "today") : all;
      const promises = await tx`select concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name) as person, pr.promise, pr.due_on
                                from promises pr join people p on p.id = pr.person_id
                                where pr.author_pastor = ${c.pastorId} and pr.status = 'open' and pr.due_on <= current_date + 7 order by pr.due_on`;
      return [
        ...picks.map((r) => ({ title: `${r.suggest === "call" ? "Call" : "Text"} ${r.name}`, notes: r.reason, dueDate: today, realm: "church", type: "task" })),
        ...(full ? [{ title: `Check in with everyone (${listed.length})`, notes: listed.map((r) => r.name).join(", "), dueDate: today, realm: "church", type: "task" }] : []),
        ...promises.map((r) => ({ title: `${r.promise} (${r.person})`, notes: "Promise from Freeway Care", dueDate: r.due_on, realm: "church", type: "task" })),
      ];
    },
  },
  {
    name: "pco_guest_workflow",
    description: "Admin: put guests who hit 6 weeks without connecting (no group or team) on a PCO People workflow so staff see them in PCO. Give workflow_id the first time (the number in the workflow's PCO URL). dry_run lists who would be added. Each guest is added once.",
    inputSchema: obj({ workflow_id: { type: "string" }, dry_run: { type: "boolean" } }),
    runSystem: async (sql, a, c, deps) => {
      const wf = str(a, "workflow_id", false);
      if (wf && !/^\d+$/.test(wf)) throw new ToolError("workflow_id is the number in the workflow's PCO URL.");
      if (wf) await sql`update churches set pco_guest_workflow_id = ${wf} where id = ${c.churchId}`;
      const [ch] = await sql`select pco_guest_workflow_id as w from churches where id = ${c.churchId}`;
      if (!ch.w) throw new ToolError("Which PCO workflow? Give workflow_id (the number in its PCO URL).");
      const guests = await sql`select g.* from guests_unconnected(${c.churchId}) g
                               where not exists (select 1 from pco_workflow_cards w where w.person_id = g.person_id and w.workflow_id = ${ch.w})`;
      if (bool(a, "dry_run")) return { workflow_id: ch.w, would_add: guests.map((g) => ({ name: g.name, first_visit_on: g.first_visit_on })) };
      const creds = deps.pcoCreds ?? { appId: Deno.env.get("PCO_APP_ID") ?? "", secret: Deno.env.get("PCO_SECRET") ?? "" };
      if (!creds.appId || !creds.secret) throw new ToolError("PCO isn't connected yet: PCO_APP_ID and PCO_SECRET are missing from Supabase secrets.");
      const f = deps.pcoFetch ?? fetch;
      const added: string[] = [], failed: string[] = [];
      for (const g of guests) {
        const res = await f(`https://api.planningcenteronline.com/people/v2/workflows/${ch.w}/cards`, {
          method: "POST", headers: { authorization: "Basic " + btoa(`${creds.appId}:${creds.secret}`), "content-type": "application/json" },
          body: JSON.stringify({ data: { type: "WorkflowCard", attributes: { person_id: g.pco_id } } }),
        });
        if (!res.ok) { failed.push(`${g.name} (${res.status})`); continue; }
        const card = await res.json().catch(() => ({}));
        await sql`insert into pco_workflow_cards (church_id, person_id, workflow_id, pco_card_id) values (${c.churchId}, ${g.person_id}, ${ch.w}, ${card?.data?.id ?? null})
                  on conflict do nothing`;
        added.push(g.name);
      }
      return { workflow_id: ch.w, added, failed };
    },
  },
];

// ── Muse signals (§10): pending until the admin confirms the person ──
const signalTools: Tool[] = [
  {
    name: "list_pending_signals",
    description: "Life events Muse noticed (who, type, date, link), waiting for the admin to confirm the person. Suggest who it is; confirm only after the pastor agrees.",
    inputSchema: obj({}), annotations: { readOnlyHint: true },
    run: async (tx) => tx`select s.id, s.name, s.event_type, s.event_date, s.source_url, s.photo_path is not null as has_photo,
        concat_ws(' ', p.first_name, p.last_name) as suggested_person, s.created_at
      from pending_signals s left join people p on p.id = s.suggested_person_id where s.status = 'pending' order by s.created_at`,
  },
  {
    name: "confirm_signal",
    description: "Admin: confirm a pending signal is this person (default: the suggested match). It becomes a life event on their timeline and can drive a pick.",
    inputSchema: obj({ signal_id: { type: "string" }, person: P }, ["signal_id"]),
    run: async (tx, a) => {
      const id = str(a, "signal_id")!; if (!UUID.test(id)) throw new ToolError("signal_id from list_pending_signals.");
      const who = a.person ? (await person(tx, str(a, "person"))).id : null;
      const [{ le }] = await tx`select confirm_signal(${id}, ${who}) as le`;
      return { life_event: le };
    },
  },
  {
    name: "dismiss_signal",
    description: "Admin: drop a pending signal that's wrong or not ours to act on. It is kept as dismissed, not used.",
    inputSchema: obj({ signal_id: { type: "string" } }, ["signal_id"]),
    run: async (tx, a) => { await tx`select dismiss_signal(${str(a, "signal_id")})`; return { ok: true }; },
  },
];

// ── Leader care (§10d.7) and the board snapshot (§10d.8) ──
const leaderTools: Tool[] = [
  {
    name: "leader_care",
    description: "Leaders (group/team leads, Pauls, care volunteers, marked leaders) with their roles, last check-in, whether due (14-day rhythm), and private burnout signals (serving every week 8+ weeks, 2+ roles, replying less). Openers are about them, not their ministry. Signals are for pastors only: never put them in a text.",
    inputSchema: obj({ mine_only: { type: "boolean" } }), annotations: { readOnlyHint: true },
    run: async (tx, a) => tx`select name, roles, last_contact, due, signals, opener from leader_care(${bool(a, "mine_only")})
                             order by cardinality(signals) desc, due desc, name`,
  },
  {
    name: "create_leader_thankyou",
    description: "December leader thank-you: opens a batch named 'Leader thank-you <year>' (admin) and returns every leader with what they do. Write one warm, specific, varied thank-you per leader in the pastor's voice (thank them for who they are and one concrete thing), then add_drafts and finish_drafting. No burnout signals in any text.",
    inputSchema: obj({}),
    run: async (tx, _a, c) => {
      if (c.role !== "admin") throw new ToolError("Batches are for the admin pastor.");
      const name = `Leader thank-you ${new Date().getFullYear()}`;
      const [b] = (await tx`select id, name, status from batches where name = ${name} and status in ('draft','review')`).length
        ? await tx`select id, name, status from batches where name = ${name} and status in ('draft','review')`
        : await tx`insert into batches (name, occasion) values (${name}, 'leader_thankyou') returning id, name, status`;
      const leaders = await tx`select name, roles from leader_care(false) where phone is not null order by name`;
      return { batch: b.name, leaders, next: "Write one thank-you per leader, then add_drafts with this batch name." };
    },
  },
  {
    name: "board_snapshot",
    description: "Monthly board snapshot, counts only (no names, no Care Levels): people in groups/teams, with a Paul, mentorships and generations, real conversations, care tasks and meal trains, prayers answered and testimonies shared with permission, new guests and how many stayed connected 6 weeks, out of reach and the change from last month. Default: last month. Admin only. Write it up as a one-page doc for the board packet.",
    inputSchema: obj({ month: { type: "string", description: "YYYY-MM-DD, any day in the month; default last month" } }),
    run: async (tx, a, c) => {
      if (c.role !== "admin") throw new ToolError("The board snapshot is for the admin pastor.");
      return (await tx`select board_snapshot(${date(a, "month") ?? null}::date) as d`)[0].d;
    },
  },
];

// ── Family ministry (§10d.6): kids/youth pastors, scoped to their families. No direct texts to children. ──
type Fam = { household_id: string; family: string; parents: { id: string; name: string; phone: string | null; do_not_text: boolean; band_label: string | null }[];
             kids: { id: string; name: string; age: number }[]; band: string | null };
async function families(tx: TransactionSql): Promise<Fam[]> {
  return await tx`select household_id, family, parents, kids, band from my_families()` as unknown as Fam[];
}
/** A family by household id, family name, or any parent's or kid's name. */
async function family(tx: TransactionSql, ref: string | null): Promise<Fam> {
  if (!ref) throw new ToolError(`Missing "family".`);
  const fs = await families(tx);
  const r = ref.toLowerCase();
  const hit = fs.filter((f) => f.household_id === ref || f.family.toLowerCase().includes(r)
    || [...f.parents, ...f.kids].some((x) => x.name.toLowerCase() === r || x.name.toLowerCase().split(" ")[0] === r));
  if (hit.length === 1) return hit[0];
  if (!hit.length) throw new ToolError(`No family "${ref}" among yours.`);
  throw new ToolError(`"${ref}" matches ${hit.length} families: ${hit.map((f) => f.family).join(", ")}. Which one?`);
}
async function child(tx: TransactionSql, ref: string | null): Promise<{ id: string; name: string; family: string }> {
  if (!ref) throw new ToolError(`Missing "child".`);
  const r = ref.toLowerCase();
  const all = (await families(tx)).flatMap((f) => f.kids.map((k) => ({ ...k, family: f.family })));
  const hit = all.filter((k) => k.id === ref || k.name.toLowerCase() === r || `${k.name} ${k.family}`.toLowerCase().startsWith(r)
    || k.name.toLowerCase() === r.split(" ")[0] && k.family.toLowerCase().includes(r.split(" ").slice(1).join(" ")));
  if (hit.length === 1) return hit[0];
  if (!hit.length) throw new ToolError(`No child "${ref}" in your families.`);
  throw new ToolError(`"${ref}" matches ${hit.map((k) => `${k.name} (${k.family})`).join(", ")}. Which one?`);
}
async function cueBatch(tx: TransactionSql) {
  const [c] = await tx`select c.id, c.week_of, c.question, b.id as batch_id, b.status from parent_cues c join batches b on b.id = c.batch_id
                        where c.pastor_id = auth.uid() order by c.week_of desc limit 1`;
  if (!c) throw new ToolError("No parent cue yet. Call create_parent_cue first.");
  return c;
}

const familyTools: Tool[] = [
  {
    name: "today_families",
    description: "Today's family picks (up to 3, sized to your rhythm): parents, kids, a one-line reason and a suggested opener aimed at helping the parent lead. gentle=true means the family's pastor is caring for them right now: keep it personal, no ministry ask.",
    inputSchema: obj({}), annotations: { readOnlyHint: true }, roles: FAMILY_ROLES,
    run: async (tx) => tx`select family, parents, kids, reason, opener, gentle, aware_pastor from today_families()`,
  },
  {
    name: "list_families",
    description: "All your families (households with kids in your age range): parents with their Care Level label only, kids with ages, last contact, rhythm, whether due.",
    inputSchema: obj({}), annotations: { readOnlyHint: true }, roles: FAMILY_ROLES,
    run: async (tx) => tx`select family, parents, kids, band_label, aware_pastor, last_contact, rhythm_days, due from my_families() order by due desc, family`,
  },
  {
    name: "get_family",
    description: "One family: parents (Care Level label only; never reasons), kids with milestones and your notes, handoffs, and a banner if their pastor is caring for them now.",
    inputSchema: obj({ family: { type: "string", description: "Family name, a parent's or kid's name, or id" } }, ["family"]),
    annotations: { readOnlyHint: true }, roles: FAMILY_ROLES,
    run: async (tx, a) => (await tx`select get_family(${(await family(tx, str(a, "family"))).household_id}) as f`)[0].f,
  },
  {
    name: "log_family_contact",
    description: "Log that you connected with a family (text, call, in person). Goes to the parent you name, or the first parent.",
    inputSchema: obj({ family: { type: "string" }, parent: { type: "string", description: "Which parent (optional)" },
                       channel: { type: "string", enum: ["sms", "call", "in_person", "email", "card"] } }, ["family"]),
    roles: FAMILY_ROLES,
    run: async (tx, a) => {
      const f = await family(tx, str(a, "family"));
      const pr = str(a, "parent", false)?.toLowerCase();
      const p = pr ? f.parents.find((x) => x.name.toLowerCase().startsWith(pr)) : f.parents[0];
      if (!p) throw new ToolError(`No parent "${a.parent}" in ${f.family}.`);
      await tx`select log_family_contact(${p.id}, ${oneOf(a, "channel", ["sms", "call", "in_person", "email", "card"], false) ?? "sms"})`;
      return { logged: p.name, family: f.family };
    },
  },
  {
    name: "add_child_note",
    description: "A private note on a child (only you can read it unless share_with_pastors). kind 'working_on' = what they're working on (memory verse, a habit, a question they asked).",
    inputSchema: obj({ child: { type: "string" }, body: { type: "string" }, kind: { type: "string", enum: ["note", "working_on"] },
                       share_with_pastors: { type: "boolean", description: "Share with Pastor Roy and Elissa" } }, ["child", "body"]),
    roles: FAMILY_ROLES,
    run: async (tx, a) => {
      const k = await child(tx, str(a, "child"));
      const shared = bool(a, "share_with_pastors")
        ? (await tx`select coalesce(array_agg(id), '{}') as ids from pastors where church_id = my_church_id() and role in ('admin','pastor') and active`)[0].ids : [];
      await tx`insert into child_notes (person_id, kind, body, shared_with)
               values (${k.id}, ${oneOf(a, "kind", ["note", "working_on"], false) ?? "note"}, ${str(a, "body")}, ${shared}::uuid[])`;
      return { child: k.name, shared: shared.length > 0 };
    },
  },
  {
    name: "add_child_milestone",
    description: "Record a child's milestone: first_visit, salvation, baptism, first_serve, moved_up (a class), to_youth, other. Salvation/baptism/first serve also set the date on their profile.",
    inputSchema: obj({ child: { type: "string" }, kind: { type: "string", enum: ["first_visit", "salvation", "baptism", "first_serve", "moved_up", "to_youth", "other"] },
                       on: { type: "string", description: "YYYY-MM-DD, default today" }, note: { type: "string" } }, ["child", "kind"]),
    roles: FAMILY_ROLES,
    run: async (tx, a) => {
      const k = await child(tx, str(a, "child"));
      const kind = oneOf(a, "kind", ["first_visit", "salvation", "baptism", "first_serve", "moved_up", "to_youth", "other"]);
      await tx`select add_child_milestone(${k.id}, ${kind}, ${date(a, "on") ?? null}::date, ${str(a, "note", false)})`;
      return { child: k.name, milestone: kind };
    },
  },
  {
    name: "set_family_rhythm",
    description: "How often to connect: for one family (days), or your default for all families (7, 14 or 30) when no family is given.",
    inputSchema: obj({ family: { type: "string" }, days: { type: "integer" } }, ["days"]),
    roles: FAMILY_ROLES,
    run: async (tx, a) => {
      const d = Number(a.days);
      if (!a.family) {
        if (![7, 14, 30].includes(d)) throw new ToolError("Default rhythm is 7, 14 or 30 days.");
        await tx`select set_family_settings(${d})`;
        return { default_rhythm_days: d };
      }
      const f = await family(tx, str(a, "family"));
      await tx`select set_family_rhythm(${f.household_id}, ${d})`;
      return { family: f.family, rhythm_days: d };
    },
  },
  {
    name: "create_parent_cue",
    description: "Weekly parent cue. Save what kids learned Sunday (story, big idea, one question); opens this week's batch and returns each family to write for (one parent per family, kids' names). Then write a short, varied text per family in the pastor's voice with one dinner-table question and the child's name, and call add_parent_cue_drafts. Families in a hard season are left out on purpose.",
    inputSchema: obj({ week_of: { type: "string", description: "YYYY-MM-DD (any day that week); default this week" },
                       story: { type: "string" }, big_idea: { type: "string" }, question: { type: "string" } }, ["story", "big_idea", "question"]),
    roles: FAMILY_ROLES,
    run: async (tx, a) => {
      const rows = await tx`select batch_id, family, parent_name, kids from create_parent_cue(${date(a, "week_of") ?? null}::date,
                             ${str(a, "story")}, ${str(a, "big_idea")}, ${str(a, "question")})`;
      return { write_for: rows.map((r) => ({ family: r.family, parent: r.parent_name, kids: r.kids })),
               next: "Write one text per family, then add_parent_cue_drafts. The pastor reviews and sends in the app." };
    },
  },
  {
    name: "add_parent_cue_drafts",
    description: "Add this week's parent-cue drafts: one per family, to the parent create_parent_cue named. Checked against the pastor's voice, banned phrases, and variation (no two drafts start the same). If anything fails, nothing is saved. Never text a child.",
    inputSchema: obj({ drafts: { type: "array", items: obj({ family: { type: "string" }, body: { type: "string" } }, ["family", "body"]) } }, ["drafts"]),
    roles: FAMILY_ROLES,
    run: async (tx, a) => {
      const c = await cueBatch(tx);
      if (!["draft", "review"].includes(c.status)) throw new ToolError(`This week's cue batch is ${c.status}.`);
      const who = new Map((await tx`select household_id, parent_id, parent_name from create_parent_cue(${c.week_of}::date,
                    (select story from parent_cues where id = ${c.id}), (select big_idea from parent_cues where id = ${c.id}), ${c.question})`)
                    .map((r) => [r.household_id as string, r]));
      const list = (a.drafts as Args[] | undefined) ?? [];
      if (!list.length) throw new ToolError("No drafts given.");
      const problems: string[] = []; const rows: { person_id: string; body: string; family: string }[] = [];
      for (const d of list) {
        const f = await family(tx, str(d, "family"));
        const p = who.get(f.household_id);
        if (!p) { problems.push(`${f.family}: not on this week's cue list`); continue; }
        const body = str(d, "body")!;
        const v = await draftCheck(tx, body, "batch", null);
        if (v.length) problems.push(`${f.family}: ${v.join("; ")}`);
        rows.push({ person_id: p.parent_id, body, family: f.family });
      }
      const existing = await tx`select body from drafts where batch_id = ${c.batch_id} and status <> 'skipped'`;
      const variation = checkBatchVariation([...existing.map((e) => e.body as string), ...rows.map((r) => r.body)]);
      if (problems.length || variation.length) throw new ToolError(`Rewrite (nothing was saved): ${[...problems, ...variation].join(" | ")}`);
      const [{ n }] = await tx`select coalesce(max(sort_order), 0)::int as n from drafts where batch_id = ${c.batch_id}`;
      let i = n;
      for (const r of rows) {
        await tx`insert into drafts (batch_id, person_id, body, sort_order) values (${c.batch_id}, ${r.person_id}, ${r.body}, ${++i})
                 on conflict (batch_id, person_id) where person_id is not null do update set body = excluded.body`;
      }
      return { added: rows.map((r) => r.family) };
    },
  },
  {
    name: "get_parent_cue",
    description: "This week's parent cue and its drafts (family, text, status).",
    inputSchema: obj({}), annotations: { readOnlyHint: true }, roles: FAMILY_ROLES,
    run: async (tx) => {
      const c = await cueBatch(tx);
      const names = new Map((await families(tx)).flatMap((f) => f.parents.map((p) => [p.id, `${p.name} (${f.family})`] as const)));
      const drafts = await tx`select id, person_id, body, status from drafts where batch_id = ${c.batch_id} order by sort_order`;
      return { week_of: c.week_of, question: c.question, status: c.status,
               drafts: drafts.map((d) => ({ id: d.id, to: names.get(d.person_id) ?? "?", body: d.body, status: d.status })) };
    },
  },
  {
    name: "finish_parent_cue",
    description: "Mark this week's cue drafts ready for the pastor's review in the app. Does not approve or send anything.",
    inputSchema: obj({}), roles: FAMILY_ROLES,
    run: async (tx) => {
      const c = await cueBatch(tx);
      if (c.status !== "draft") throw new ToolError(`Already ${c.status}.`);
      const bodies = (await tx`select body from drafts where batch_id = ${c.batch_id}`).map((r) => r.body as string);
      if (!bodies.length) throw new ToolError("Add drafts first.");
      await tx`update batches set status = 'review' where id = ${c.batch_id}`;
      return { drafts: bodies.length, next: "Review and send in the app (Batches)." };
    },
  },
  {
    name: "handoff_to_youth",
    description: "Children's pastor: hand a child moving up to the youth pastor, with a note. Also lists kids near the youth age when called with list=true.",
    inputSchema: obj({ child: { type: "string" }, note: { type: "string" }, list: { type: "boolean" } }),
    roles: FAMILY_ROLES,
    run: async (tx, a) => {
      if (bool(a, "list")) return tx`select name, family, birthday, handed_off from moving_to_youth(60)`;
      const k = await child(tx, str(a, "child"));
      await tx`select handoff_to_youth(${k.id}, ${str(a, "note")})`;
      return { handed_off: k.name };
    },
  },
  {
    name: "flag_for_pastor",
    description: "Tell the family's pastor (Roy/Elissa) something they should know, with a short reason. Don't include anything the family shared in confidence without their OK.",
    inputSchema: obj({ family: { type: "string" }, reason: { type: "string" } }, ["family", "reason"]),
    roles: FAMILY_ROLES,
    run: async (tx, a) => {
      const f = await family(tx, str(a, "family"));
      await tx`select flag_for_pastor(${f.household_id}, ${str(a, "reason")})`;
      return { flagged: f.family };
    },
  },
];

// ── Step 24: data requests + audit log (SPEC §7, §9 screen 10) ─────────────────
const dataRequestTools: Tool[] = [
  {
    name: "log_data_request",
    description: "A person asked to see what the church keeps about them (view) or to have it deleted (delete). Logs the request for the admin; deletion happens within 7 days, in the app, by the admin. Claude never deletes people.",
    inputSchema: obj({ person: P, kind: { type: "string", enum: ["view", "delete"] }, note: { type: "string", maxLength: 300 } }, ["person", "kind"]),
    run: async (tx, a) => {
      const p = await person(tx, str(a, "person"));
      const kind = oneOf(a, "kind", ["view", "delete"] as const, true);
      const [{ id }] = await tx`select request_data(${p.id}, ${kind}, ${str(a, "note", false)}) as id`;
      return { request_id: id, person: p.name, kind, next: kind === "delete" ? "Roy completes it in the app within 7 days." : "Roy prepares a summary to go over with them." };
    },
  },
  {
    name: "list_data_requests",
    description: "Admin: open data requests (and ones finished in the last 90 days), with due dates and overdue flags.",
    inputSchema: obj({ include_all: { type: "boolean" } }), annotations: { readOnlyHint: true },
    run: async (tx, a) => tx`select * from list_data_requests(${a.include_all === true})`,
  },
  {
    name: "data_request_summary",
    description: "Admin: for a 'view' request, the facts and counts kept about the person, to go over with them. Never ratings, never sensitive text. The read is audited.",
    inputSchema: obj({ request_id: { type: "string" } }, ["request_id"]),
    run: async (tx, a) => {
      const id = str(a, "request_id")!; if (!UUID.test(id)) throw new ToolError("request_id from list_data_requests.");
      return (await tx`select data_request_summary(${id}) as s`)[0].s;
    },
  },
  {
    name: "audit_log",
    description: "Admin: who read or changed what, when, and whether through the app, Claude, or the system. No content. Optional: days (default 7), person, sensitive_only.",
    inputSchema: obj({ days: { type: "integer", minimum: 1, maximum: 365 }, person: P, sensitive_only: { type: "boolean" } }),
    annotations: { readOnlyHint: true },
    run: async (tx, a) => {
      const who = a.person ? (await person(tx, str(a, "person"))).id : null;
      return tx`select * from audit_feed(${Number(a.days ?? 7)}, ${who}, ${a.sensitive_only === true})`;
    },
  },
];

export const tools: Tool[] = [...readTools, ...writeTools, ...pcoTools, ...attendanceTools, ...todayTools, ...batchTools, ...restTools, ...summaryTools, ...careTools, ...ringTools, ...networkTools, ...eventTools, ...circleTools, ...prayerTeamTools, ...leaderTools, ...commsTools, ...pushTools, ...integrationTools, ...signalTools, ...dataRequestTools, ...familyTools];
