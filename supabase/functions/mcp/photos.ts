// Muse photos: copy one public image into the private signal-photos bucket. Never a public URL.
import type { PhotoStore } from "./tools.ts";

const TYPES: Record<string, string> = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp" };
const MAX = 5 * 1024 * 1024;

/** https, a real host name (no IP literals, no localhost/internal names). */
export function allowedPhotoUrl(raw: string): boolean {
  let u: URL;
  try { u = new URL(raw); } catch { return false; }
  const h = u.hostname.toLowerCase();
  if (u.protocol !== "https:" || u.username || u.password || u.port) return false;
  if (!h.includes(".") || /^[\d.]+$/.test(h) || h.includes(":") || h.startsWith("[")) return false;
  return !/(^|\.)(localhost|local|internal|supabase\.co|supabase\.in)$/.test(h);
}

export function storagePhotos(base: string, serviceKey: string, fetchFn: typeof fetch = fetch): PhotoStore {
  const auth = { authorization: `Bearer ${serviceKey}`, apikey: serviceKey };
  return {
    async save(churchId, url) {
      if (!allowedPhotoUrl(url)) throw new Error("photo_url must be a public https image link");
      const r = await fetchFn(url, { signal: AbortSignal.timeout(8000), redirect: "follow" });
      if (!r.ok) throw new Error(`photo link answered ${r.status}`);
      const type = (r.headers.get("content-type") ?? "").split(";")[0].trim().toLowerCase();
      if (!TYPES[type]) throw new Error("not a jpeg, png or webp image");
      const buf = new Uint8Array(await r.arrayBuffer());
      if (buf.byteLength > MAX) throw new Error("photo is over 5 MB");
      const path = `${churchId}/${crypto.randomUUID()}.${TYPES[type]}`;
      const up = await fetchFn(`${base}/storage/v1/object/signal-photos/${path}`, {
        method: "POST", headers: { ...auth, "content-type": type }, body: buf });
      if (!up.ok) throw new Error(`storage ${up.status}`);
      return path;
    },
    async remove(paths) {
      if (!paths.length) return;
      await fetchFn(`${base}/storage/v1/object/signal-photos`, {
        method: "DELETE", headers: { ...auth, "content-type": "application/json" }, body: JSON.stringify({ prefixes: paths }) });
    },
  };
}
