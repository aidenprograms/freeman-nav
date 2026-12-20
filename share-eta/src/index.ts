/**
 * Freeman Nav shared ETA.
 *
 *   POST /api/trip                 -> { tripId, writeToken, viewerUrl }      (app, at trip start)
 *   POST /api/trip/:id/update      Authorization: Bearer <writeToken>        (app, every ~20 s)
 *   POST /api/trip/:id/end         Authorization: Bearer <writeToken>        (app, on arrival / cancel)
 *   GET  /api/trip/:id/state       public read-only latest state            (viewer page)
 *   GET  /t/:id                    viewer page                              (link sent by text)
 *
 * Privacy: only the latest point is stored (no trail). The write token is stored only as a
 * SHA-256 hash. Data is deleted 60 min after arrival, after 30 min without updates, or 12 h
 * after creation, whichever comes first.
 */
import { DurableObject } from "cloudflare:workers";
import { viewerHtml } from "./viewer";

export interface Env {
  TRIPS: DurableObjectNamespace<Trip>;
}

const ID_RE = /^[A-Za-z0-9_-]{22}$/;
const INACTIVITY_MS = 30 * 60_000;
const AFTER_ARRIVAL_MS = 60 * 60_000;
const MAX_LIFETIME_MS = 12 * 60 * 60_000;
const MIN_UPDATE_INTERVAL_MS = 3_000;

export interface TripUpdate {
  lat: number;
  lon: number;
  heading?: number | null;
  speedMph?: number | null;
  etaEpoch: number; // seconds
  remainingMiles?: number | null;
  destName?: string | null;
}

export interface PublicState {
  status: "active" | "arrived";
  destName: string | null;
  etaEpoch: number | null;
  remainingMiles: number | null;
  lat: number | null;
  lon: number | null;
  heading: number | null;
  speedMph: number | null;
  updatedAt: number | null;
  arrivedAt: number | null;
}

interface Meta {
  tokenHash: string;
  createdAt: number;
  status: "active" | "arrived";
  destName: string | null;
  arrivedAt: number | null;
  lastUpdateAt: number | null;
}

type Result<T> = { ok: true; value: T } | { ok: false; status: number; error: string };

function b64url(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function randomId(n: number): string {
  return b64url(crypto.getRandomValues(new Uint8Array(n)));
}

export async function sha256(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return b64url(new Uint8Array(d));
}

function num(v: unknown, min: number, max: number): number | null {
  return typeof v === "number" && Number.isFinite(v) && v >= min && v <= max ? v : null;
}

function cleanName(v: unknown): string | null {
  if (typeof v !== "string") return null;
  const t = v.replace(/[\u0000-\u001f]/g, "").trim().slice(0, 80);
  return t.length ? t : null;
}

export function validateUpdate(body: unknown): TripUpdate | null {
  if (!body || typeof body !== "object") return null;
  const b = body as Record<string, unknown>;
  const lat = num(b.lat, -90, 90), lon = num(b.lon, -180, 180), eta = num(b.etaEpoch, 1e9, 1e10);
  if (lat === null || lon === null || eta === null) return null;
  return {
    lat, lon, etaEpoch: eta,
    heading: num(b.heading, 0, 360),
    speedMph: num(b.speedMph, 0, 250),
    remainingMiles: num(b.remainingMiles, 0, 5000),
    destName: cleanName(b.destName),
  };
}

export class Trip extends DurableObject<Env> {
  private async meta(): Promise<Meta | undefined> {
    const m = await this.ctx.storage.get<Meta>("meta");
    if (m && Date.now() - m.createdAt > MAX_LIFETIME_MS) {
      await this.ctx.storage.deleteAll();
      return undefined;
    }
    return m;
  }

  async init(tokenHash: string, destName: string | null): Promise<boolean> {
    if (await this.ctx.storage.get("meta")) return false;
    const meta: Meta = { tokenHash, createdAt: Date.now(), status: "active", destName, arrivedAt: null, lastUpdateAt: null };
    await this.ctx.storage.put("meta", meta);
    await this.ctx.storage.setAlarm(Date.now() + INACTIVITY_MS);
    return true;
  }

  async update(tokenHash: string, u: TripUpdate): Promise<Result<null>> {
    const m = await this.meta();
    if (!m) return { ok: false, status: 404, error: "not found" };
    if (m.tokenHash !== tokenHash) return { ok: false, status: 401, error: "bad token" };
    if (m.status !== "active") return { ok: false, status: 409, error: "trip ended" };
    const now = Date.now();
    if (m.lastUpdateAt && now - m.lastUpdateAt < MIN_UPDATE_INTERVAL_MS) return { ok: false, status: 429, error: "too fast" };
    m.lastUpdateAt = now;
    if (u.destName) m.destName = u.destName;
    await this.ctx.storage.put({ meta: m, loc: { ...u, updatedAt: now } });
    await this.ctx.storage.setAlarm(now + INACTIVITY_MS);
    return { ok: true, value: null };
  }

  async end(tokenHash: string): Promise<Result<null>> {
    const m = await this.meta();
    if (!m) return { ok: false, status: 404, error: "not found" };
    if (m.tokenHash !== tokenHash) return { ok: false, status: 401, error: "bad token" };
    m.status = "arrived";
    m.arrivedAt = Date.now();
    await this.ctx.storage.put("meta", m);
    await this.ctx.storage.delete("loc"); // location is no longer needed once arrived
    await this.ctx.storage.setAlarm(Date.now() + AFTER_ARRIVAL_MS);
    return { ok: true, value: null };
  }

  async state(): Promise<PublicState | null> {
    const m = await this.meta();
    if (!m) return null;
    const loc = await this.ctx.storage.get<TripUpdate & { updatedAt: number }>("loc");
    return {
      status: m.status,
      destName: m.destName,
      etaEpoch: loc?.etaEpoch ?? null,
      remainingMiles: loc?.remainingMiles ?? null,
      lat: loc?.lat ?? null,
      lon: loc?.lon ?? null,
      heading: loc?.heading ?? null,
      speedMph: loc?.speedMph ?? null,
      updatedAt: loc?.updatedAt ?? null,
      arrivedAt: m.arrivedAt,
    };
  }

  async alarm(): Promise<void> {
    await this.ctx.storage.deleteAll();
  }
}

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store", "access-control-allow-origin": "*" },
  });
}

function bearer(req: Request): string | null {
  const h = req.headers.get("authorization") ?? "";
  const m = /^Bearer ([A-Za-z0-9_-]{20,100})$/.exec(h);
  return m ? m[1] : null;
}

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);
    const parts = url.pathname.split("/").filter(Boolean);

    if (req.method === "POST" && url.pathname === "/api/trip") {
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const tripId = randomId(16);
      const writeToken = randomId(32);
      const ok = await env.TRIPS.get(env.TRIPS.idFromName(tripId)).init(await sha256(writeToken), cleanName(body.destName));
      if (!ok) return json({ error: "collision" }, 500);
      return json({ tripId, writeToken, viewerUrl: `${url.origin}/t/${tripId}` }, 201);
    }

    if (parts[0] === "api" && parts[1] === "trip" && parts[2] && ID_RE.test(parts[2])) {
      const stub = env.TRIPS.get(env.TRIPS.idFromName(parts[2]));
      const action = parts[3];
      if (req.method === "GET" && action === "state") {
        const s = await stub.state();
        return s ? json(s) : json({ error: "not found" }, 404);
      }
      if (req.method === "POST" && (action === "update" || action === "end")) {
        const token = bearer(req);
        if (!token) return json({ error: "missing token" }, 401);
        const hash = await sha256(token);
        let r: Result<null>;
        if (action === "update") {
          const u = validateUpdate(await req.json().catch(() => null));
          if (!u) return json({ error: "invalid body" }, 400);
          r = await stub.update(hash, u);
        } else {
          r = await stub.end(hash);
        }
        return r.ok ? json({ ok: true }) : json({ error: r.error }, r.status);
      }
      return json({ error: "not found" }, 404);
    }

    if (req.method === "GET" && parts[0] === "t" && parts[1] && ID_RE.test(parts[1]) && parts.length === 2) {
      return new Response(viewerHtml(parts[1]), {
        headers: {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "no-store",
          "x-robots-tag": "noindex, nofollow",
          "referrer-policy": "no-referrer",
          "content-security-policy":
            "default-src 'none'; script-src 'self' 'unsafe-inline' https://unpkg.com; style-src 'unsafe-inline' https://unpkg.com; " +
            "img-src data: blob: https:; connect-src 'self' https://tiles.openfreemap.org; worker-src blob:; font-src https:",
        },
      });
    }

    if (url.pathname === "/") return new Response("Freeman Nav ETA sharing.", { headers: { "content-type": "text/plain" } });
    return json({ error: "not found" }, 404);
  },
} satisfies ExportedHandler<Env>;
