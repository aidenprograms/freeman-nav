/**
 * Live transit times for Freeman Nav, for the feeds that need an API key. The keys stay here as
 * Worker secrets; the app never sees them. Feeds without keys (Transitous, Pace, Amtraker, CTA
 * alerts) are fetched by the app itself.
 *
 *   GET /transit/v1/status                     which agencies have keys (booleans only)
 *   GET /transit/v1/mbta/trip/:tripId          MBTA predictions for one trip (track, skips, cancel)
 *   GET /transit/v1/mbta/stop/:stopId          next MBTA departures at a stop or station
 *   GET /transit/v1/mbta/alerts?route=Red,210  active MBTA alerts for those routes
 *   GET /transit/v1/cta/train/:stopId          CTA Train Tracker arrivals (stop 3xxxx or station 4xxxx)
 *   GET /transit/v1/cta/bus/:stopId?rt=22      CTA Bus Tracker predictions at a stop
 *   GET /transit/v1/metra/tripupdates          Metra's GTFS-realtime feed, passed through unchanged
 *                                              (Metra's license: riders' apps must get it from our host)
 *
 * CTA gives no trip ids that match the schedule, so CTA times are only ever shown as live
 * departures at a stop, never attached to a planned trip.
 *
 * Every JSON answer says when its data was fetched (fetchedAt) and how old it is (ageSec), so the
 * app can refuse to call old data "Live". Times are epoch seconds (UTC); zones are handled here.
 * The Metra feed is not parsed here (the free plan allows 10 ms of CPU); its age is in headers.
 *
 * Cost control: answers are cached (20 s MBTA and CTA, 30 s Metra), identical requests that
 * arrive together share one upstream call, failures back off, and callers and upstream calls
 * are rate-limited.
 */
import { parseISO, parseLocal } from "./tz";

export interface RateLimiter {
  limit(o: { key: string }): Promise<{ success: boolean }>;
}

export interface TransitEnv {
  MBTA_API_KEY?: string;
  CTA_TRAIN_KEY?: string;
  CTA_BUS_KEY?: string;
  METRA_API_KEY?: string;
  /** Per caller IP. */
  TRANSIT_CLIENT_LIMIT?: RateLimiter;
  /** Upstream calls per service per minute, so strangers can't spend the agencies' daily quotas.
   *  LOW (25/min): CTA Train (50k/day quota), Metra, alerts. HIGH (60/min): MBTA, CTA Bus (100k/day). */
  TRANSIT_UPSTREAM_LOW?: RateLimiter;
  TRANSIT_UPSTREAM_HIGH?: RateLimiter;
}

export interface Deps {
  fetch: (input: string, init?: RequestInit) => Promise<Response>;
  now: () => number; // ms
  cache: Cache | null;
}

export type Agency = "mbta" | "cta-train" | "cta-bus";

export const TTL_SEC = { mbta: 20, "cta-train": 20, "cta-bus": 20, metra: 30, alerts: 60 } as const;
/** Keep serving the last good copy (marked stale) this long when an upstream fails. */
const STALE_MAX_SEC = 300;
/** After a failure, wait before asking that upstream again. */
const BACKOFF_SEC = [15, 30, 60, 120];

export const USER_AGENT = "FreemanNav/1.0.9 (+https://github.com/aidenprograms/freeman-nav)";

export interface StopEvent {
  stopId: string;
  arr: number | null;
  dep: number | null;
  arrDelay?: number | null;
  depDelay?: number | null;
  skipped: boolean;
  /** false when the source itself says this time is only the schedule. */
  estimated: boolean;
  track: string | null;
}

export interface LiveTrip {
  tripId: string;
  startDate?: string | null;
  routeId?: string | null;
  cancelled: boolean;
  stops: StopEvent[];
}

export interface Departure {
  tripId: string | null;
  run?: string | null;
  route: string;
  headsign: string | null;
  stopId: string;
  time: number;
  live: boolean;
  delayed: boolean;
  cancelled: boolean;
  track: string | null;
  serviceDate?: string | null;
}

export interface TransitAlert {
  id: string;
  header: string;
  description: string | null;
  severity: "info" | "warning" | "severe";
  routes: string[];
  stops: string[];
  url: string | null;
  start: number | null;
  end: number | null;
}

export interface LiveReport {
  agency: Agency;
  source: string;
  fetchedAt: number; // epoch s
  ageSec: number;
  /** Time the agency stamped on its own data, when it gives one. */
  feedTime: number | null;
  stale: boolean;
  trips?: LiveTrip[];
  departures?: Departure[];
  alerts?: TransitAlert[];
}

export class UpstreamError extends Error {
  constructor(message: string, readonly status = 502, readonly retryAfterSec?: number) { super(message); }
}

interface Entry { at: number; data: unknown }

/** Per-isolate state. Cleared by tests between cases. */
const mem = new Map<string, Entry>();
const inflight = new Map<string, Promise<Entry>>();
const failures = new Map<string, { until: number; count: number }>();
const clientHits = new Map<string, { windowStart: number; n: number }>();
const MEM_MAX = 400;

export function resetTransitState(): void {
  mem.clear(); inflight.clear(); failures.clear(); clientHits.clear();
}

function remember(key: string, e: Entry): void {
  mem.delete(key);
  mem.set(key, e);
  while (mem.size > MEM_MAX) mem.delete(mem.keys().next().value as string);
}

/**
 * Fresh copy from this isolate, the location's cache, a request already on its way, or upstream.
 * On upstream failure, the last good copy (up to 5 min old) is returned and marked stale.
 */
export async function cached(
  key: string, ttlSec: number, deps: Deps, load: () => Promise<unknown>, gate?: () => Promise<void>, shareable = true,
): Promise<{ entry: Entry; how: "hit" | "shared" | "miss" | "stale" }> {
  const now = deps.now();
  const m = mem.get(key);
  if (m && now - m.at < ttlSec * 1000) return { entry: m, how: "hit" };

  const pending = inflight.get(key);
  if (pending) {
    try { return { entry: await pending, how: "shared" }; } catch (e) { return staleOr(m, now, e); }
  }

  const fail = failures.get(key);
  if (fail && now < fail.until) return staleOr(m, now, new UpstreamError("upstream backing off", 503, Math.ceil((fail.until - now) / 1000)));

  const p = (async (): Promise<Entry> => {
    const fromCache = shareable ? await cacheGet(deps, key, ttlSec) : null;
    if (fromCache) { remember(key, fromCache); return fromCache; }
    if (gate) await gate();
    const data = await load();
    const e = { at: deps.now(), data };
    remember(key, e);
    failures.delete(key);
    if (shareable) await cachePut(deps, key, e, ttlSec);
    return e;
  })();
  inflight.set(key, p);
  try {
    return { entry: await p, how: "miss" };
  } catch (err) {
    const f = failures.get(key);
    const count = (f?.count ?? 0) + 1;
    const wait = err instanceof UpstreamError && err.retryAfterSec ? err.retryAfterSec : BACKOFF_SEC[Math.min(count, BACKOFF_SEC.length) - 1];
    if (!(err instanceof UpstreamError && err.status === 503 && err.message === "not configured")) {
      failures.set(key, { until: deps.now() + wait * 1000, count });
    }
    return staleOr(m, now, err);
  } finally {
    inflight.delete(key);
  }
}

function staleOr(m: Entry | undefined, now: number, err: unknown): { entry: Entry; how: "stale" } {
  if (m && now - m.at < STALE_MAX_SEC * 1000) return { entry: m, how: "stale" };
  throw err;
}

const CACHE_ORIGIN = "https://transit-cache.freeman-nav.invalid/";

async function cacheGet(deps: Deps, key: string, ttlSec: number): Promise<Entry | null> {
  if (!deps.cache) return null;
  try {
    const r = await deps.cache.match(CACHE_ORIGIN + encodeURIComponent(key));
    if (!r) return null;
    const e = (await r.json()) as Entry;
    return deps.now() - e.at < ttlSec * 1000 ? e : null;
  } catch { return null; }
}

async function cachePut(deps: Deps, key: string, e: Entry, ttlSec: number): Promise<void> {
  if (!deps.cache) return;
  try {
    await deps.cache.put(CACHE_ORIGIN + encodeURIComponent(key), new Response(JSON.stringify(e), {
      headers: { "content-type": "application/json", "cache-control": `max-age=${ttlSec}` },
    }));
  } catch { /* the cache is a bonus; memory still works */ }
}

// ---- helpers ----

const SAFE_ID = /^[A-Za-z0-9_.:\-]{1,80}$/;
const DIGITS = /^\d{1,6}$/;
const ROUTE = /^[A-Za-z0-9]{1,8}$/;

function report(agency: Agency, source: string, entry: Entry, how: string, deps: Deps, extra: Partial<LiveReport>): LiveReport {
  const now = deps.now();
  return {
    agency, source, fetchedAt: Math.floor(entry.at / 1000), ageSec: Math.max(0, Math.round((now - entry.at) / 1000)),
    feedTime: null, stale: how === "stale", ...extra,
  };
}

async function getJSON(deps: Deps, url: string, headers: Record<string, string> = {}): Promise<unknown> {
  const r = await deps.fetch(url, { headers: { "user-agent": USER_AGENT, accept: "application/json", ...headers } });
  if (r.status === 429) throw new UpstreamError("upstream rate limit", 503, 60);
  if (!r.ok) throw new UpstreamError(`upstream ${r.status}`);
  try { return await r.json(); } catch { throw new UpstreamError("upstream sent bad JSON"); }
}

function arr<T>(x: T | T[] | null | undefined): T[] {
  return x == null ? [] : Array.isArray(x) ? x : [x];
}

/** MBTA alert severity runs 0-10. */
function severityWord(n: number): TransitAlert["severity"] {
  return n >= 7 ? "severe" : n >= 3 ? "warning" : "info";
}

// ---- MBTA (V3 API) ----

interface JsonApi {
  data?: { id: string; type: string; attributes: Record<string, any>; relationships?: Record<string, { data?: { id: string } | null }> }[];
  included?: { id: string; type: string; attributes: Record<string, any> }[];
}

function mbtaHeaders(env: TransitEnv): Record<string, string> {
  return env.MBTA_API_KEY ? { "x-api-key": env.MBTA_API_KEY } : {};
}

function mbtaTracks(doc: JsonApi): Map<string, string | null> {
  const m = new Map<string, string | null>();
  for (const i of doc.included ?? []) if (i.type === "stop") m.set(i.id, i.attributes.platform_code ?? null);
  return m;
}

export function mbtaTrip(doc: JsonApi, tripId: string): LiveTrip {
  const tracks = mbtaTracks(doc);
  const stops: StopEvent[] = [];
  let cancelledStops = 0;
  for (const p of doc.data ?? []) {
    if (p.type !== "prediction") continue;
    const a = p.attributes;
    const stopId = p.relationships?.stop?.data?.id ?? "";
    const rel = a.schedule_relationship as string | null;
    const skipped = rel === "SKIPPED" || rel === "CANCELLED";
    if (rel === "CANCELLED") cancelledStops++;
    stops.push({ stopId, arr: parseISO(a.arrival_time), dep: parseISO(a.departure_time), skipped, estimated: true, track: tracks.get(stopId) ?? null });
  }
  const n = stops.length;
  return { tripId, cancelled: n > 0 && cancelledStops === n, stops };
}

export function mbtaDepartures(doc: JsonApi): Departure[] {
  const tracks = mbtaTracks(doc);
  const heads = new Map<string, string>();
  for (const i of doc.included ?? []) if (i.type === "trip") heads.set(i.id, i.attributes.headsign);
  const out: Departure[] = [];
  for (const p of doc.data ?? []) {
    if (p.type !== "prediction") continue;
    const a = p.attributes;
    const rel = a.schedule_relationship as string | null;
    // MBTA display guidelines: no departure time means riders can't board (e.g. last stop).
    const t = parseISO(a.departure_time);
    if (t === null && rel !== "CANCELLED") continue;
    const tripId = p.relationships?.trip?.data?.id ?? null;
    const stopId = p.relationships?.stop?.data?.id ?? "";
    out.push({
      tripId, route: p.relationships?.route?.data?.id ?? "", headsign: (tripId && heads.get(tripId)) || a.trip_headsign || null,
      stopId, time: t ?? parseISO(a.arrival_time) ?? 0, live: true, delayed: false,
      cancelled: rel === "CANCELLED" || rel === "SKIPPED", track: tracks.get(stopId) ?? null,
    });
  }
  return out.sort((x, y) => x.time - y.time);
}

export function mbtaAlerts(doc: JsonApi): TransitAlert[] {
  return (doc.data ?? []).map((d) => {
    const a = d.attributes;
    const ents = arr(a.informed_entity) as { route?: string; stop?: string }[];
    const period = arr(a.active_period)[0] as { start?: string; end?: string } | undefined;
    return {
      id: d.id, header: a.header ?? a.short_header ?? "", description: a.description ?? null,
      severity: severityWord(Number(a.severity ?? 0)),
      routes: [...new Set(ents.map((e) => e.route).filter(Boolean) as string[])],
      stops: [...new Set(ents.map((e) => e.stop).filter(Boolean) as string[])],
      url: a.url ?? null, start: parseISO(period?.start), end: parseISO(period?.end),
    };
  });
}

// ---- Metra (GTFS-realtime, passed through) ----

async function metraFeed(env: TransitEnv, deps: Deps): Promise<Uint8Array> {
  const r = await deps.fetch("https://gtfspublic.metrarr.com/gtfs/public/tripupdates", {
    headers: { authorization: `Bearer ${env.METRA_API_KEY}`, "user-agent": USER_AGENT },
  });
  if (r.status === 429) throw new UpstreamError("upstream rate limit", 503, 60);
  if (!r.ok) throw new UpstreamError(`upstream ${r.status}`);
  const bytes = new Uint8Array(await r.arrayBuffer());
  // A protobuf FeedMessage starts with its header (field 1, length-delimited): byte 0x0A.
  if (bytes.length < 2 || bytes[0] !== 0x0a) throw new UpstreamError("upstream sent something that is not a GTFS-realtime feed");
  return bytes;
}

// ---- CTA ----

const CHICAGO = "America/Chicago";

export function ctaTrainDepartures(doc: any): { departures: Departure[]; feedTime: number | null } {
  const t = doc?.ctatt;
  if (!t) throw new UpstreamError("upstream sent an unexpected answer");
  const code = String(t.errCd ?? "0");
  // 0 = OK. Anything else with no arrivals is an error worth reporting, not "no trains".
  if (code !== "0" && !t.eta) throw new UpstreamError(`Train Tracker error ${code}`);
  const departures = arr(t.eta).map((e: any): Departure => {
    const fault = e.isFlt === "1";
    const sched = e.isSch === "1";
    return {
      tripId: null, run: e.rn ?? null, route: e.rt ?? "", headsign: e.destNm ?? null, stopId: String(e.stpId ?? ""),
      time: parseLocal(e.arrT, CHICAGO) ?? 0, live: !sched && !fault, delayed: e.isDly === "1", cancelled: false, track: null,
    };
  }).filter((d) => d.time > 0);
  return { departures: departures.sort((a, b) => a.time - b.time), feedTime: parseLocal(t.tmst, CHICAGO) };
}

/** Bus Tracker dynamic action types that mean the trip will not run, or that its time is unknown. */
const BUS_CANCELLED = new Set([1, 12, 18]);
const BUS_UNKNOWN = new Set([14, 15, 16, 17]);

export function ctaBusDepartures(doc: any): Departure[] {
  const b = doc?.["bustime-response"];
  if (!b) throw new UpstreamError("upstream sent an unexpected answer");
  const prd = arr(b.prd);
  if (!prd.length) {
    const msgs = arr(b.error).map((e: any) => String(e.msg ?? ""));
    // "No service scheduled" / "No arrival times" are real answers: nothing is coming.
    if (msgs.length && !msgs.some((m) => /no (service|arrival|data)/i.test(m))) throw new UpstreamError(`Bus Tracker: ${msgs[0]}`);
    return [];
  }
  return prd.map((p: any): Departure => {
    const dyn = Number(p.dyn ?? 0);
    const delayed = p.dly === true || p.dly === "true" || p.prdctdn === "DLY";
    return {
      // Bus Tracker's trip numbers (tatripid, origtatripno) are not the GTFS trip_ids Transitous
      // uses (checked against live data, Dec 2026), so they are never offered for trip matching.
      tripId: null, run: p.vid ? String(p.vid) : null, route: String(p.rt ?? ""), headsign: p.des ?? null, stopId: String(p.stpid ?? ""),
      time: parseLocal(p.prdtm, CHICAGO) ?? 0, live: !delayed && !BUS_UNKNOWN.has(dyn) && !BUS_CANCELLED.has(dyn),
      delayed, cancelled: BUS_CANCELLED.has(dyn), track: null, serviceDate: p.stsd ? String(p.stsd).replace(/-/g, "") : null,
    };
  }).filter((d) => d.time > 0).sort((a, b) => a.time - b.time);
}

// ---- router ----

function out(data: unknown, status = 200, how?: string): Response {
  const headers: Record<string, string> = { "content-type": "application/json", "cache-control": "no-store" };
  if (how) headers["x-freeman-cache"] = how;
  return new Response(JSON.stringify(data), { status, headers });
}

function err(status: number, error: string, retryAfter?: number): Response {
  const r = out({ error }, status);
  if (retryAfter) r.headers.set("retry-after", String(retryAfter));
  return r;
}

async function allowClient(env: TransitEnv, ip: string, deps: Deps): Promise<boolean> {
  if (env.TRANSIT_CLIENT_LIMIT) {
    try { return (await env.TRANSIT_CLIENT_LIMIT.limit({ key: ip })).success; } catch { /* fall through */ }
  }
  // Fallback: 120 requests a minute per caller per isolate.
  const now = deps.now();
  const h = clientHits.get(ip);
  if (!h || now - h.windowStart > 60_000) { clientHits.set(ip, { windowStart: now, n: 1 }); return true; }
  h.n++;
  if (clientHits.size > 2000) clientHits.clear();
  return h.n <= 120;
}

function upstreamGate(env: TransitEnv, service: string): () => Promise<void> {
  return async () => {
    const limiter = service === "mbta" || service === "cta-bus" ? env.TRANSIT_UPSTREAM_HIGH : env.TRANSIT_UPSTREAM_LOW;
    if (!limiter) return;
    let ok = true;
    try { ok = (await limiter.limit({ key: service })).success; } catch { ok = true; }
    if (!ok) throw new UpstreamError("upstream budget used up", 503, 30);
  };
}

function routesParam(url: URL): string[] | null {
  const raw = url.searchParams.get("route");
  if (!raw) return [];
  const list = raw.split(",").map((s) => s.trim()).filter(Boolean);
  if (list.length > 10 || !list.every((r) => SAFE_ID.test(r))) return null;
  return [...new Set(list)].sort();
}

export async function handleTransit(req: Request, env: TransitEnv, deps: Deps): Promise<Response> {
  if (req.method !== "GET") return err(405, "method not allowed");
  const url = new URL(req.url);
  const p = url.pathname.split("/").filter(Boolean); // ["transit","v1",agency,kind,id]
  if (p[1] !== "v1") return err(404, "not found");

  const ip = req.headers.get("cf-connecting-ip") ?? "local";
  if (!(await allowClient(env, ip, deps))) return err(429, "too many requests", 60);

  if (p[2] === "status" && p.length === 3) {
    return out({
      mbta: { live: true, key: !!env.MBTA_API_KEY },
      metra: { live: !!env.METRA_API_KEY },
      ctaTrain: { live: !!env.CTA_TRAIN_KEY },
      ctaBus: { live: !!env.CTA_BUS_KEY },
    });
  }

  try {
    const [agency, kind, id] = [p[2], p[3], p[4] ? decodeURIComponent(p[4]) : undefined];
    if (p.length > 5) return err(404, "not found");

    if (agency === "mbta") {
      const H = mbtaHeaders(env);
      const base = "https://api-v3.mbta.com";
      if (kind === "trip" && id && SAFE_ID.test(id)) {
        const { entry, how } = await cached(`mbta:trip:${id}`, TTL_SEC.mbta, deps,
          () => getJSON(deps, `${base}/predictions?filter%5Btrip%5D=${encodeURIComponent(id)}&include=stop`, H), upstreamGate(env, "mbta"));
        return out(report("mbta", "MBTA V3 API", entry, how, deps, { trips: [mbtaTrip(entry.data as JsonApi, id)] }), 200, how);
      }
      if (kind === "stop" && id && SAFE_ID.test(id)) {
        const { entry, how } = await cached(`mbta:stop:${id}`, TTL_SEC.mbta, deps,
          () => getJSON(deps, `${base}/predictions?filter%5Bstop%5D=${encodeURIComponent(id)}&include=stop,trip&sort=departure_time&page%5Blimit%5D=30`, H), upstreamGate(env, "mbta"));
        return out(report("mbta", "MBTA V3 API", entry, how, deps, { departures: mbtaDepartures(entry.data as JsonApi) }), 200, how);
      }
      if (kind === "alerts" && !id) {
        const routes = routesParam(url);
        if (!routes || !routes.length) return err(400, "route=… required");
        const { entry, how } = await cached(`mbta:alerts:${routes.join(",")}`, TTL_SEC.alerts, deps,
          () => getJSON(deps, `${base}/alerts?filter%5Broute%5D=${routes.map(encodeURIComponent).join(",")}&filter%5Bdatetime%5D=NOW`, H), upstreamGate(env, "alerts"));
        return out(report("mbta", "MBTA V3 API", entry, how, deps, { alerts: mbtaAlerts(entry.data as JsonApi) }), 200, how);
      }
    }

    if (agency === "metra" && kind === "tripupdates" && !id) {
      if (!env.METRA_API_KEY) return err(503, "not configured");
      const { entry, how } = await cached("metra:tripupdates", TTL_SEC.metra, deps,
        () => metraFeed(env, deps), upstreamGate(env, "metra"), false);
      return new Response(entry.data as Uint8Array, {
        headers: {
          "content-type": "application/x-protobuf", "cache-control": "no-store", "x-freeman-cache": how,
          "x-fetched-at": String(Math.floor(entry.at / 1000)),
          "x-age-sec": String(Math.max(0, Math.round((deps.now() - entry.at) / 1000))),
          "x-stale": how === "stale" ? "1" : "0",
        },
      });
    }

    if (agency === "cta") {
      if (kind === "train" && id && DIGITS.test(id)) {
        if (!env.CTA_TRAIN_KEY) return err(503, "not configured");
        const param = id.startsWith("4") ? "mapid" : "stpid"; // 4xxxx = station, 3xxxx = platform
        const { entry, how } = await cached(`cta:train:${id}`, TTL_SEC["cta-train"], deps,
          () => getJSON(deps, `https://lapi.transitchicago.com/api/1.0/ttarrivals.aspx?key=${encodeURIComponent(env.CTA_TRAIN_KEY!)}&${param}=${id}&outputType=JSON`),
          upstreamGate(env, "cta-train"));
        const r = ctaTrainDepartures(entry.data);
        return out(report("cta-train", "CTA Train Tracker", entry, how, deps, { feedTime: r.feedTime, departures: r.departures }), 200, how);
      }
      if (kind === "bus" && id && DIGITS.test(id)) {
        if (!env.CTA_BUS_KEY) return err(503, "not configured");
        const rt = url.searchParams.get("rt");
        if (rt !== null && !ROUTE.test(rt)) return err(400, "bad route");
        const { entry, how } = await cached(`cta:bus:${id}:${rt ?? ""}`, TTL_SEC["cta-bus"], deps,
          () => getJSON(deps, `https://www.ctabustracker.com/bustime/api/v3/getpredictions?key=${encodeURIComponent(env.CTA_BUS_KEY!)}&stpid=${id}${rt ? `&rt=${rt}` : ""}&format=json`),
          upstreamGate(env, "cta-bus"));
        return out(report("cta-bus", "CTA Bus Tracker", entry, how, deps, { departures: ctaBusDepartures(entry.data) }), 200, how);
      }
    }

    return err(404, "not found");
  } catch (e) {
    if (e instanceof UpstreamError) return err(e.status, e.message, e.retryAfterSec);
    return err(502, "upstream sent data we could not read");
  }
}
