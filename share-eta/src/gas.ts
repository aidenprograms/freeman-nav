/**
 * Gas station prices for Freeman Nav (1.0.13), from Google Places API (New). The key is the Worker secret
 * GOOGLE_PLACES_KEY and never leaves this Worker.
 *
 *   POST /gas/v1/search   { mode: "route", polyline, origin: {lat, lon} }   stations along the route
 *                         { mode: "nearby", lat, lon, radiusM? }           stations around a point
 *   GET  /gas/v1/usage    searches used today and this month
 *   GET  /gas/v1/keycheck one call to another Google API, to confirm the key is restricted (refused = restricted)
 *
 * Every call needs the app's token (header x-freeman-app = Worker secret GAS_APP_TOKEN, built into the app by CI).
 * Only Text Search and Nearby Search are ever called, counted together: 30 a day (Pacific day, like Google's own
 * quota) and 900 a month. At the limit the app gets { limited: true } and shows Apple stations without prices.
 * Prices are not cached or stored here: each answer goes straight to the phone, which keeps it for the trip only.
 */
import { DurableObject } from "cloudflare:workers";
import type { RateLimiter } from "./transit";

export interface GasEnv {
  GOOGLE_PLACES_KEY?: string;
  GAS_APP_TOKEN?: string;
  EIA_API_KEY?: string;
  GAS_QUOTA?: DurableObjectNamespace<GasQuota>;
  GAS_CLIENT_LIMIT?: RateLimiter;
}

export const DAY_LIMIT = 30;
export const MONTH_LIMIT = 900;
const PLACES = "https://places.googleapis.com/v1/places";
/** Only what the app shows. */
const FIELDS = ["id", "displayName", "location", "fuelOptions", "currentOpeningHours.openNow", "formattedAddress"];
const MAX_RESULTS = 20;
const MAX_RADIUS_M = 50_000;

export interface Station {
  id: string;
  name: string;
  lat: number;
  lon: number;
  address: string | null;
  openNow: boolean | null;
  /** grade -> { price per gallon in USD, updated (epoch s) } */
  prices: Record<string, { price: number; updated: number | null }>;
  /** Seconds and meters from the route's start to the station (route searches only). */
  routeSec: number | null;
  routeM: number | null;
}

const GRADES: Record<string, string> = {
  REGULAR_UNLEADED: "regular", MIDGRADE: "midgrade", PREMIUM: "premium", DIESEL: "diesel",
};

/** Pacific calendar day and month, the same day boundary as Google's daily quota. */
export function quotaDay(ms: number): { day: string; month: string } {
  const d = new Intl.DateTimeFormat("en-CA", { timeZone: "America/Los_Angeles", year: "numeric", month: "2-digit", day: "2-digit" })
    .format(new Date(ms));
  return { day: d, month: d.slice(0, 7) };
}

/** Counts searches. One instance ("quota") so the count is shared by every request. */
export class GasQuota extends DurableObject {
  /** Takes one search if there is room; returns the counts either way. */
  async take(nowMs: number): Promise<{ ok: boolean; day: number; month: number }> {
    const { day, month } = quotaDay(nowMs);
    const d = (await this.ctx.storage.get<number>(`d:${day}`)) ?? 0;
    const m = (await this.ctx.storage.get<number>(`m:${month}`)) ?? 0;
    if (d >= DAY_LIMIT || m >= MONTH_LIMIT) return { ok: false, day: d, month: m };
    await this.ctx.storage.put({ [`d:${day}`]: d + 1, [`m:${month}`]: m + 1 });
    return { ok: true, day: d + 1, month: m + 1 };
  }

  async usage(nowMs: number): Promise<{ day: number; month: number }> {
    const { day, month } = quotaDay(nowMs);
    return { day: (await this.ctx.storage.get<number>(`d:${day}`)) ?? 0, month: (await this.ctx.storage.get<number>(`m:${month}`)) ?? 0 };
  }
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
}

/** Same length and every byte compared, so the token can't be guessed by timing. */
function sameToken(a: string, b: string): boolean {
  if (!a || !b || a.length !== b.length) return false;
  let x = 0;
  for (let i = 0; i < a.length; i++) x |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return x === 0;
}

export function toStations(doc: any): Station[] {
  const places: any[] = doc?.places ?? [];
  const routes: any[] = doc?.routingSummaries ?? [];
  return places.map((p, i) => {
    const prices: Station["prices"] = {};
    for (const f of p.fuelOptions?.fuelPrices ?? []) {
      const g = GRADES[f.type];
      const pr = f.price;
      if (!g || !pr || pr.currencyCode !== "USD") continue;
      const v = Number(pr.units ?? 0) + (pr.nanos ?? 0) / 1e9;
      if (!(v > 0.5 && v < 15)) continue;   // impossible prices are dropped
      prices[g] = { price: Math.round(v * 1000) / 1000, updated: f.updateTime ? Math.floor(Date.parse(f.updateTime) / 1000) : null };
    }
    const leg = routes[i]?.legs?.[0];
    return {
      id: p.id, name: p.displayName?.text ?? "Gas station", lat: p.location?.latitude, lon: p.location?.longitude,
      address: p.formattedAddress ?? null, openNow: p.currentOpeningHours?.openNow ?? null, prices,
      routeSec: leg?.duration ? parseInt(leg.duration, 10) : null, routeM: leg?.distanceMeters ?? null,
    };
  }).filter((s) => typeof s.lat === "number" && typeof s.lon === "number");
}

export async function handleGas(req: Request, env: GasEnv, f: typeof fetch = fetch, nowMs = Date.now()): Promise<Response | null> {
  const url = new URL(req.url);
  if (!url.pathname.startsWith("/gas/v1/")) return null;
  if (!env.GAS_APP_TOKEN || !sameToken(req.headers.get("x-freeman-app") ?? "", env.GAS_APP_TOKEN)) return json({ error: "not allowed" }, 401);
  const ip = req.headers.get("cf-connecting-ip") ?? "unknown";
  if (env.GAS_CLIENT_LIMIT && !(await env.GAS_CLIENT_LIMIT.limit({ key: ip })).success) return json({ error: "slow down" }, 429);
  const quota = env.GAS_QUOTA?.get(env.GAS_QUOTA.idFromName("quota"));

  if (url.pathname === "/gas/v1/usage" && req.method === "GET") {
    const u = quota ? await quota.usage(nowMs) : { day: 0, month: 0 };
    return json({ ...u, dayLimit: DAY_LIMIT, monthLimit: MONTH_LIMIT, places: !!env.GOOGLE_PLACES_KEY, average: !!env.EIA_API_KEY });
  }
  if (url.pathname === "/gas/v1/keycheck" && req.method === "GET") {
    if (!env.GOOGLE_PLACES_KEY) return json({ key: false });
    // A key limited to Places API (New) must refuse the Geocoding API. A refused call costs nothing.
    const r = await f(`https://maps.googleapis.com/maps/api/geocode/json?address=Boston&key=${encodeURIComponent(env.GOOGLE_PLACES_KEY)}`);
    const d: any = await r.json().catch(() => ({}));
    return json({ key: true, geocodingStatus: d.status ?? `http ${r.status}`, restricted: d.status === "REQUEST_DENIED" });
  }
  if (url.pathname !== "/gas/v1/search" || req.method !== "POST") return json({ error: "not found" }, 404);
  if (!env.GOOGLE_PLACES_KEY || !quota) return json({ limited: true, reason: "no key" });

  let body: any;
  try { body = await req.json(); } catch { return json({ error: "bad request" }, 400); }
  const okNum = (v: unknown, lo: number, hi: number) => typeof v === "number" && v >= lo && v <= hi;
  let endpoint: string, payload: any;
  if (body?.mode === "route" && typeof body.polyline === "string" && body.polyline.length > 4 && body.polyline.length < 20_000
      && okNum(body.origin?.lat, -90, 90) && okNum(body.origin?.lon, -180, 180)) {
    endpoint = `${PLACES}:searchText`;
    payload = {
      textQuery: "gas station", includedType: "gas_station", strictTypeFiltering: true, maxResultCount: MAX_RESULTS,
      searchAlongRouteParameters: { polyline: { encodedPolyline: body.polyline } },
      routingParameters: { origin: { latitude: body.origin.lat, longitude: body.origin.lon }, travelMode: "DRIVE" },
    };
  } else if (body?.mode === "nearby" && okNum(body.lat, -90, 90) && okNum(body.lon, -180, 180)) {
    endpoint = `${PLACES}:searchNearby`;
    payload = {
      includedTypes: ["gas_station"], maxResultCount: MAX_RESULTS, rankPreference: "DISTANCE",
      locationRestriction: { circle: { center: { latitude: body.lat, longitude: body.lon },
                                       radius: Math.min(MAX_RADIUS_M, Math.max(500, Number(body.radiusM) || 8_000)) } },
    };
  } else {
    return json({ error: "bad request" }, 400);
  }

  const t = await quota.take(nowMs);
  if (!t.ok) return json({ limited: true, reason: "daily or monthly limit", day: t.day, month: t.month });
  const mask = FIELDS.map((x) => `places.${x}`).concat(body.mode === "route" ? ["routingSummaries"] : []).join(",");
  const r = await f(endpoint, {
    method: "POST",
    headers: { "content-type": "application/json", "X-Goog-Api-Key": env.GOOGLE_PLACES_KEY, "X-Goog-FieldMask": mask },
    body: JSON.stringify(payload),
  });
  if (!r.ok) {
    // Never pass Google's error text through: it can echo request details.
    return json({ error: "station search failed", status: r.status, limited: r.status === 429, day: t.day, month: t.month }, 502);
  }
  const doc: any = await r.json();
  return json({ stations: toStations(doc), fetchedAt: Math.floor(nowMs / 1000), day: t.day, month: t.month });
}
