// Freeway Care · Planning Center People → app sync (SPEC §10, §16).
// PCO is the master for basics. A field a pastor edited in the app is never
// overwritten silently: if PCO changes it too, a pco_conflicts row is created.
// Runs as the database owner (system), so writes are audited with via='system'.
import type { Sql } from "npm:postgres@3.4.7";

export const SYNCED_FIELDS = ["first_name", "last_name", "nickname", "gender", "birthdate", "phone_e164", "email", "photo_url"] as const;
type Field = typeof SYNCED_FIELDS[number];
type Vals = Record<Field, string | null>;

export interface PcoCreds { appId: string; secret: string }
export type FetchFn = (url: string, init: RequestInit) => Promise<Response>;

interface JsonApi { data: Item[]; included?: Item[]; links?: { next?: string } }
interface Item { id: string; type: string; attributes: Record<string, unknown>; relationships?: Record<string, { data: { id: string; type: string } | { id: string; type: string }[] | null }> }

export interface SyncResult { seen: number; created: number; updated: number; skipped: number; conflicts: number }

const BASE = "https://api.planningcenteronline.com/people/v2/people?per_page=100&include=emails,phone_numbers,households";

function e164(raw: unknown): string | null {
  if (typeof raw !== "string" || !raw.trim()) return null;
  if (raw.startsWith("+")) return "+" + raw.slice(1).replace(/\D/g, "");
  const d = raw.replace(/\D/g, "");
  if (d.length === 10) return "+1" + d;
  if (d.length === 11 && d.startsWith("1")) return "+" + d;
  return null;
}
function gender(raw: unknown): "m" | "f" | null {
  const g = String(raw ?? "").toLowerCase();
  return g.startsWith("m") ? "m" : g.startsWith("f") ? "f" : null;
}
function rel(item: Item, key: string): { id: string; type: string }[] {
  const d = item.relationships?.[key]?.data;
  return !d ? [] : Array.isArray(d) ? d : [d];
}

/** Fetch one page of PCO People (with phones, emails, households). Waits out PCO rate limits. */
export async function fetchPcoPage(url: string, creds: PcoCreds, fetchFn: FetchFn = fetch) {
  const auth = "Basic " + btoa(`${creds.appId}:${creds.secret}`);
  for (let attempt = 0; attempt < 5; attempt++) {
    const res = await fetchFn(url, { headers: { authorization: auth, accept: "application/json" } });
    if (res.status === 429) {   // PCO rate limit: wait and retry the same page
      await new Promise((r) => setTimeout(r, 1000 * Math.min(20, Number(res.headers.get("retry-after") ?? 20))));
      continue;
    }
    if (!res.ok) throw new Error(`PCO ${res.status}: ${(await res.text()).slice(0, 200)}`);
    const body = await res.json() as JsonApi;
    const included = new Map<string, Item>();
    for (const i of body.included ?? []) included.set(`${i.type}:${i.id}`, i);
    return { people: body.data, included, next: body.links?.next ?? null };
  }
  throw new Error("PCO rate limit: gave up after 5 tries");
}

function toVals(p: Item, included: Map<string, Item>): { vals: Vals; household: Item | null; inactive: boolean; membership: string } {
  const a = p.attributes;
  const phones = rel(p, "phone_numbers").map((r) => included.get(`PhoneNumber:${r.id}`)).filter(Boolean) as Item[];
  const mobile = phones.find((x) => x.attributes.primary && /mobile|cell/i.test(String(x.attributes.location)))
    ?? phones.find((x) => /mobile|cell/i.test(String(x.attributes.location)))
    ?? phones.find((x) => x.attributes.primary) ?? phones[0];
  const emails = rel(p, "emails").map((r) => included.get(`Email:${r.id}`)).filter(Boolean) as Item[];
  const email = emails.find((x) => x.attributes.primary) ?? emails[0];
  const hh = rel(p, "households").map((r) => included.get(`Household:${r.id}`)).filter(Boolean)[0] ?? null;
  const avatar = typeof a.avatar === "string" && !/default|no_photo/i.test(a.avatar) ? a.avatar : null;
  return {
    vals: {
      first_name: (a.first_name as string) || null,
      last_name: (a.last_name as string) || null,
      nickname: (a.nickname as string) || null,
      gender: gender(a.gender),
      birthdate: (a.birthdate as string) || null,
      phone_e164: mobile ? (e164(mobile.attributes.e164) ?? e164(mobile.attributes.number)) : null,
      email: email ? String(email.attributes.address).toLowerCase() : null,
      photo_url: avatar,
    },
    household: hh,
    inactive: String(a.status ?? "active") === "inactive",
    membership: String(a.membership ?? ""),
  };
}

export interface SyncOptions { budgetMs?: number; maxPages?: number }
export interface SyncChunk extends SyncResult { run_id: string; done: boolean; busy?: boolean; pages: number }

/**
 * Sync in chunks so a big directory never hits the Edge Function time limit.
 * Each call resumes the open run (or starts one), works PCO pages until the time budget is used,
 * saves counts + position after every page, and returns. Call again until done = true.
 */
export async function syncPco(sql: Sql, churchId: string, creds: PcoCreds, fetchFn: FetchFn = fetch, opts: SyncOptions = {}): Promise<SyncChunk> {
  const budgetMs = opts.budgetMs ?? 45_000;
  const t0 = Date.now();

  // Close runs nobody can finish: no progress for a day, or lost their position.
  await sql`update pco_sync_runs set finished_at = now(), ok = false, error = 'Stopped before finishing; a new sync starts fresh.'
            where church_id = ${churchId} and finished_at is null and (lease_until is null or lease_until < now())
              and (next_url is null or coalesce(progress_at, started_at) < now() - interval '24 hours')`;
  const [busy] = await sql`select id from pco_sync_runs where church_id = ${churchId} and finished_at is null and lease_until > now() limit 1`;
  if (busy) return { run_id: busy.id, done: false, busy: true, pages: 0, seen: 0, created: 0, updated: 0, skipped: 0, conflicts: 0 };

  const leaseSecs = Math.ceil(budgetMs / 1000) + 60;
  let [run] = await sql`
    update pco_sync_runs set lease_until = now() + make_interval(secs => ${leaseSecs})
    where id = (select id from pco_sync_runs where church_id = ${churchId} and finished_at is null
                  and (lease_until is null or lease_until < now()) order by started_at desc limit 1 for update skip locked)
    returning *`;
  if (!run) {
    [run] = await sql`insert into pco_sync_runs (church_id, next_url, progress_at, lease_until)
                      values (${churchId}, ${BASE}, now(), now() + make_interval(secs => ${leaseSecs})) returning *`;
  }
  const r: SyncResult = { seen: run.seen, created: run.created, updated: run.updated, skipped: run.skipped, conflicts: run.conflicts };
  let url: string | null = run.next_url;
  let pages: number = run.pages;
  let chunkPages = 0;
  try {
    const allow = new Set((await sql`select pco_id from pco_import_allowlist where church_id = ${churchId}`).map((x) => x.pco_id));
    const pastors = await sql`select id, gender from pastors where church_id = ${churchId} and active and role in ('admin','pastor') order by created_at`;

    while (url && Date.now() - t0 < budgetMs && (opts.maxPages === undefined || chunkPages < opts.maxPages)) {
      const { people, included, next } = await fetchPcoPage(url, creds, fetchFn);
      for (const p of people) {
        r.seen++;
        if (allow.size && !allow.has(p.id)) { r.skipped++; continue; }
        const { vals, household, inactive, membership } = toVals(p, included);
        if (!vals.first_name) { r.skipped++; continue; }

        await sql.begin(async (tx) => {
          // household (PCO-owned)
          let householdId: string | null = null;
          if (household) {
            const [h] = await tx`
              insert into households (church_id, name, pco_household_id) values (${churchId}, ${String(household.attributes.name ?? "Household")}, ${household.id})
              on conflict (church_id, pco_household_id) do update set name = excluded.name
              returning id`;
            householdId = h.id;
          }

          let [cur] = await tx`select * from people where church_id = ${churchId} and pco_id = ${p.id}`;
          if (!cur && vals.phone_e164) {   // link a person entered by hand before PCO knew about them
            // Only when exactly one unlinked person has the number: families share phones.
            const hits = await tx`select * from people where church_id = ${churchId} and pco_id is null and phone_e164 = ${vals.phone_e164} limit 2`;
            if (hits.length === 1) { cur = hits[0]; await tx`update people set pco_id = ${p.id} where id = ${cur.id}`; }
          }

          if (!cur && inactive) { r.skipped++; return; }   // never import people PCO already marks inactive
          if (!cur) {   // a person whose data was deleted on request never comes back
            const [gone] = await tx`select 1 from deleted_people where church_id = ${churchId} and pco_id_hash = pco_hash(${p.id})`;
            if (gone) { r.skipped++; return; }
          }
          if (!cur) {
            const assigned = pastors.find((x) => x.gender === vals.gender)?.id ?? null;
            const status = /member/i.test(membership) ? "member" : "guest";
            await tx`
              insert into people (church_id, household_id, pco_id, first_name, last_name, nickname, gender, birthdate,
                                  phone_e164, email, photo_url, status, assigned_pastor, pco_values, first_visit_on)
              values (${churchId}, ${householdId}, ${p.id}, ${vals.first_name}, ${vals.last_name}, ${vals.nickname}, ${vals.gender},
                      ${vals.birthdate}, ${vals.phone_e164}, ${vals.email}, ${vals.photo_url}, ${status},
                      ${assigned}, ${tx.json(vals as unknown as Record<string, string>)}, ${status === "guest" ? String(p.attributes.created_at ?? "").slice(0, 10) || null : null})`;
            r.created++;
            return;
          }

          const last = (cur.pco_values ?? {}) as Partial<Vals>;
          const set: Record<string, unknown> = {};
          const snapshot: Partial<Vals> = { ...last };
          for (const f of SYNCED_FIELDS) {
            const incoming = vals[f];
            const app = cur[f] instanceof Date ? (cur[f] as Date).toISOString().slice(0, 10) : (cur[f] ?? null);
            if (f in last && incoming === last[f]) continue;          // PCO unchanged → pastor's value stands
            snapshot[f] = incoming;
            if (app === incoming) continue;                          // already the same
            // A rough age ("he's like 4") is a placeholder: PCO's real birthday replaces it without a conflict.
            const guess = f === "birthdate" && cur.estimated_birthdate !== null
              && String(cur.birthdate) === String(cur.estimated_birthdate);
            const pastorEdited = !guess && (f in last ? app !== last[f] : app !== null);
            if (!pastorEdited) {
              set[f] = incoming;
            } else {
              const ins = await tx`
                insert into pco_conflicts (church_id, person_id, field, app_value, pco_value)
                values (${churchId}, ${cur.id}, ${f}, ${app === null ? null : String(app)}, ${incoming})
                on conflict (person_id, field) where resolved_at is null
                do update set pco_value = excluded.pco_value, detected_at = now()
                returning (xmax = 0) as inserted`;
              if (ins[0]?.inserted) r.conflicts++;
            }
          }
          if (householdId && householdId !== cur.household_id) set.household_id = householdId;
          if (inactive && !cur.pco_values?.inactive) {
            await tx`insert into pco_conflicts (church_id, person_id, field, app_value, pco_value, note)
                     values (${churchId}, ${cur.id}, 'pco_status', ${cur.status}, 'inactive', 'Marked inactive in PCO. Decide whether to change their status here.')
                     on conflict do nothing`;
            r.conflicts++;
          }
          // Gender filled in at last: put them on the matching pastor's list, unless a pastor already decided.
          if (set.gender && !cur.assigned_pastor && !cur.list_decided_at) {
            set.assigned_pastor = pastors.find((x) => x.gender === set.gender)?.id ?? null;
          }
          const newSnap = { ...snapshot, inactive };
          const changed = Object.keys(set).length > 0;
          if (changed || JSON.stringify(newSnap) !== JSON.stringify(cur.pco_values ?? {})) {
            // deno-lint-ignore no-explicit-any
            const row: Record<string, any> = { ...set, pco_values: tx.json(newSnap as unknown as Record<string, string>) };
            await tx`update people set ${tx(row)} where id = ${cur.id}`;
          }
          if (changed) r.updated++;
        });
      }
      url = next; pages++; chunkPages++;
      await sql`update pco_sync_runs set next_url = ${url}, pages = ${pages}, progress_at = now(), seen = ${r.seen}, created = ${r.created},
                updated = ${r.updated}, skipped = ${r.skipped}, conflicts = ${r.conflicts} where id = ${run.id}`;
    }
    if (!url) {
      await sql`update pco_sync_runs set finished_at = now(), ok = true, lease_until = null where id = ${run.id}`;
      await sql`update churches set pco_last_sync_at = now() where id = ${churchId}`;
    } else {
      await sql`update pco_sync_runs set lease_until = null where id = ${run.id}`;
    }
    return { ...r, run_id: run.id, done: !url, pages };
  } catch (e) {
    await sql`update pco_sync_runs set finished_at = now(), ok = false, lease_until = null, error = ${String((e as Error).message).slice(0, 500)} where id = ${run.id}`;
    throw e;
  }
}

// ── Check-Ins (kids) → attendance ──────────────────────────────────────────
// Only kids check in at Freeway. A kid's check-in also counts for the adults in their household,
// so parents show as present without anyone marking them.
const CHECKINS = "https://api.planningcenteronline.com/check_ins/v2/check_ins?per_page=100&order=created_at";

export interface CheckInResult { checkins: number; kids_marked: number; adults_marked: number; unknown_people: number; done: boolean }

export async function syncCheckIns(sql: Sql, churchId: string, creds: PcoCreds, fetchFn: FetchFn = fetch, opts: { budgetMs?: number; sinceDays?: number } = {}): Promise<CheckInResult> {
  const t0 = Date.now();
  const budgetMs = opts.budgetMs ?? 30_000;
  const [ch] = await sql`select timezone, pco_checkins_synced_to from churches where id = ${churchId}`;
  const since: Date = ch.pco_checkins_synced_to ?? new Date(Date.now() - (opts.sinceDays ?? 84) * 86_400_000);
  let url: string | null = `${CHECKINS}&where[created_at][gt]=${encodeURIComponent(since.toISOString())}`;
  const r: CheckInResult = { checkins: 0, kids_marked: 0, adults_marked: 0, unknown_people: 0, done: false };
  let newest = since;
  while (url && Date.now() - t0 < budgetMs) {
    const page = await fetchPcoPage(url, creds, fetchFn);
    for (const ci of page.people) {     // fetchPcoPage returns `data` as people; here they are check-ins
      r.checkins++;
      const pcoPerson = rel(ci, "person")[0]?.id;
      const at = new Date(String(ci.attributes.created_at));
      if (at > newest) newest = at;
      if (!pcoPerson) continue;
      const [kid] = await sql`select id, household_id from people where church_id = ${churchId} and pco_id = ${pcoPerson}`;
      if (!kid) { r.unknown_people++; continue; }
      const day = sql`(${at.toISOString()}::timestamptz at time zone ${ch.timezone})::date`;
      const k = await sql`insert into attendance (person_id, service_date, source) values (${kid.id}, ${day}, 'pco_checkin')
                          on conflict do nothing returning 1`;
      r.kids_marked += k.length;
      if (kid.household_id) {
        const a = await sql`
          insert into attendance (person_id, service_date, source)
          select p.id, ${day}, 'kid_checkin' from people p
          where p.household_id = ${kid.household_id} and p.id <> ${kid.id}
            and (p.birthdate is null or age_years(p.birthdate) >= 18)
          on conflict do nothing returning 1`;
        r.adults_marked += a.length;
      }
    }
    url = page.next;
    await sql`update churches set pco_checkins_synced_to = ${newest} where id = ${churchId}`;
  }
  r.done = !url;
  return r;
}

// ── Groups (PCO Groups) + serve teams (PCO Services) → groups / group_members ──
export interface GroupsResult { groups: number; teams: number; memberships: number; removed: number; unknown_people: number }

function groupKind(name: string): string {
  if (/women|ladies/i.test(name)) return "womens";
  if (/\bmen'?s?\b|\bmen\b/i.test(name)) return "mens";
  if (/youth|student|teen/i.test(name)) return "youth";
  return "small_group";
}

async function allPages(url: string, creds: PcoCreds, fetchFn: FetchFn) {
  const out: Item[] = [];
  let next: string | null = url;
  for (let i = 0; next && i < 50; i++) {
    const page = await fetchPcoPage(next, creds, fetchFn);
    out.push(...page.people);
    next = page.next;
  }
  return out;
}

export async function syncGroups(sql: Sql, churchId: string, creds: PcoCreds, fetchFn: FetchFn = fetch): Promise<GroupsResult> {
  const r: GroupsResult = { groups: 0, teams: 0, memberships: 0, removed: 0, unknown_people: 0 };
  // Database clock, not ours: pco_seen_at is stamped with now() there, and the two clocks can differ.
  // Text, not Date: a JS Date would drop the microseconds.
  const [{ started_at: startedAt }] = await sql`select clock_timestamp()::text as started_at`;
  const sources: { key: string; name: string; kind: string; members: string; isTeam: boolean }[] = [];

  for (const g of await allPages("https://api.planningcenteronline.com/groups/v2/groups?per_page=100", creds, fetchFn)) {
    if (g.attributes.archived_at) continue;
    const name = String(g.attributes.name ?? "Group");
    sources.push({ key: g.id, name, kind: groupKind(name), isTeam: false,
      members: `https://api.planningcenteronline.com/groups/v2/groups/${g.id}/memberships?per_page=100` });
  }
  for (const t of await allPages("https://api.planningcenteronline.com/services/v2/teams?per_page=100", creds, fetchFn)) {
    if (t.attributes.archived_at) continue;
    sources.push({ key: `svc:${t.id}`, name: String(t.attributes.name ?? "Team"), kind: "serve_team", isTeam: true,
      members: `https://api.planningcenteronline.com/services/v2/teams/${t.id}/people?per_page=100` });
  }

  const pcoToApp = new Map<string, string>(
    (await sql`select pco_id, id from people where church_id = ${churchId} and pco_id is not null`).map((x) => [x.pco_id, x.id]));

  for (const s of sources) {
    s.isTeam ? r.teams++ : r.groups++;
    const [g] = await sql`
      insert into groups (church_id, name, kind, pco_group_id, archived) values (${churchId}, ${s.name}, ${s.kind}, ${s.key}, false)
      on conflict (church_id, pco_group_id) do update set name = excluded.name, archived = false
      returning id`;
    // Services: positions each person fills on this team ("Drums, Vocals"), shown on the profile as their role.
    const positions = new Map<string, string[]>();
    if (s.isTeam) {
      try {
        const base = `https://api.planningcenteronline.com/services/v2/teams/${s.key.slice(4)}`;
        const names = new Map((await allPages(`${base}/team_positions?per_page=100`, creds, fetchFn))
          .map((p) => [p.id, String(p.attributes.name ?? "")] as [string, string]));
        for (const a of await allPages(`${base}/person_team_position_assignments?per_page=100`, creds, fetchFn)) {
          const who = rel(a, "person")[0]?.id, pos = names.get(rel(a, "team_position")[0]?.id ?? "");
          if (who && pos) positions.set(who, [...(positions.get(who) ?? []), pos]);
        }
      } catch { /* positions are a nice-to-have; membership still syncs */ }
    }
    for (const m of await allPages(s.members, creds, fetchFn)) {
      // Groups: Membership → person relationship. Services: the item is the Person itself.
      const pcoPerson = s.isTeam ? m.id : rel(m, "person")[0]?.id;
      const personId = pcoPerson ? pcoToApp.get(pcoPerson) : undefined;
      if (!personId) { r.unknown_people++; continue; }
      const role = s.isTeam ? ([...new Set(positions.get(pcoPerson!) ?? [])].join(", ") || null)
                            : (String(m.attributes.role ?? "member") || null);
      const joined = !s.isTeam && m.attributes.joined_at ? String(m.attributes.joined_at).slice(0, 10) : null;
      await sql`
        insert into group_members (group_id, person_id, role, joined_on, source, pco_seen_at)
        values (${g.id}, ${personId}, ${role}, ${joined}, 'pco', now())
        on conflict (group_id, person_id) do update set pco_seen_at = now(), role = coalesce(excluded.role, group_members.role)`;
      r.memberships++;
      if (role === "leader") await sql`update groups set leader_person_id = ${personId} where id = ${g.id}`;
    }
    r.removed += (await sql`delete from group_members where group_id = ${g.id} and source = 'pco'
                            and pco_seen_at < ${startedAt} returning 1`).length;
  }
  // Groups/teams gone or archived in PCO
  const keys = sources.map((s) => s.key);
  await sql`update groups set archived = true where church_id = ${churchId} and pco_group_id is not null
            and not (pco_group_id = any(${keys}))`;
  return r;
}
