import { SELF } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { localToEpoch, parseISO, parseLocal } from "../src/tz";
import {
  ctaBusDepartures, ctaTrainDepartures, handleTransit, mbtaAlerts, mbtaDepartures, mbtaTrip,
  resetTransitState, type Deps, type LiveReport, type TransitEnv,
} from "../src/transit";
import mbtaTripDoc from "./fixtures/mbta-trip.json";
import ctaTrainDoc from "./fixtures/cta-train.json";
import ctaBusDoc from "./fixtures/cta-bus.json";

const iso = (t: number) => new Date(t * 1000).toISOString();

describe("time zones", () => {
  it("reads Chicago wall-clock times in winter and summer", () => {
    expect(iso(parseLocal("2026-12-22T19:53:40", "America/Chicago")!)).toBe("2026-12-23T01:53:40.000Z"); // CST, -6
    expect(iso(parseLocal("20260715 08:05", "America/Chicago")!)).toBe("2026-07-15T13:05:00.000Z"); // CDT, -5
    expect(iso(parseLocal("20261222 23:59:30", "America/Chicago")!)).toBe("2026-12-23T05:59:30.000Z"); // crosses UTC midnight
  });

  it("handles the daylight-saving changes", () => {
    // Spring forward 2026-03-08: 02:30 does not exist in Chicago; it moves forward to 03:30 CDT.
    expect(iso(localToEpoch(2026, 3, 8, 2, 30, 0, "America/Chicago"))).toBe("2026-03-08T08:30:00.000Z");
    expect(iso(localToEpoch(2026, 3, 8, 3, 30, 0, "America/Chicago"))).toBe("2026-03-08T08:30:00.000Z");
    // Fall back 2026-11-01: 01:30 happens twice; the earlier (CDT) one is used.
    expect(iso(localToEpoch(2026, 11, 1, 1, 30, 0, "America/Chicago"))).toBe("2026-11-01T06:30:00.000Z");
    expect(iso(localToEpoch(2026, 11, 1, 2, 30, 0, "America/Chicago"))).toBe("2026-11-01T08:30:00.000Z");
  });

  it("refuses times it can't place", () => {
    expect(parseLocal("soon", "America/Chicago")).toBeNull();
    expect(parseLocal("2026-13-01T10:00:00", "America/Chicago")).toBeNull();
    expect(parseLocal("", "America/Chicago")).toBeNull();
    expect(parseISO("2026-12-22T19:53:40")).toBeNull(); // no offset: don't guess
    expect(iso(parseISO("2026-12-22T20:48:58-05:00")!)).toBe("2026-12-23T01:48:58.000Z");
  });
});

describe("agency adapters (real answers saved on 2026-12-22)", () => {
  it("MBTA trip predictions by trip id", () => {
    const t = mbtaTrip(mbtaTripDoc as any, "80151650");
    expect(t.cancelled).toBe(false);
    expect(t.stops.length).toBe(11);
    expect(t.stops[0]).toMatchObject({ stopId: "70082", estimated: true, skipped: false });
    expect(iso(t.stops[0].dep!)).toBe("2026-12-23T01:49:50.000Z");
  });

  it("MBTA cancelled trips and skipped stops", () => {
    const doc = structuredClone(mbtaTripDoc) as any;
    for (const p of doc.data) p.attributes.schedule_relationship = "CANCELLED";
    expect(mbtaTrip(doc, "80151650").cancelled).toBe(true);
    const one = structuredClone(mbtaTripDoc) as any;
    one.data[3].attributes.schedule_relationship = "SKIPPED";
    const t = mbtaTrip(one, "80151650");
    expect(t.cancelled).toBe(false);
    expect(t.stops[3].skipped).toBe(true);
  });

  it("MBTA departures drop predictions riders can't board", () => {
    const doc = structuredClone(mbtaTripDoc) as any;
    doc.data[0].attributes.departure_time = null; // the saved trip's last stop already has none
    const d = mbtaDepartures(doc);
    expect(d.length).toBe(9);
    expect(d.every((x) => x.live && x.tripId === "80151650")).toBe(true);
  });

  it("MBTA alerts", () => {
    const a = mbtaAlerts({ data: [{ id: "1", type: "alert", attributes: { header: "Red Line delays", severity: 7, informed_entity: [{ route: "Red", stop: "70077" }], active_period: [{ start: "2026-12-22T08:00:00-05:00", end: null }] } }] });
    expect(a[0]).toMatchObject({ header: "Red Line delays", severity: "severe", routes: ["Red"], stops: ["70077"] });
  });

  it("CTA Train Tracker: Chicago time, and schedule-based or faulty predictions are not live", () => {
    const r = ctaTrainDepartures(ctaTrainDoc);
    expect(iso(r.feedTime!)).toBe("2026-12-23T01:54:55.000Z");
    expect(r.departures[0]).toMatchObject({ route: "Pink", stopId: "30074", run: "315", tripId: null, live: true });
    expect(iso(r.departures[0].time)).toBe("2026-12-23T01:55:29.000Z");
    const doc = structuredClone(ctaTrainDoc) as any;
    doc.ctatt.eta[0].isSch = "1";
    doc.ctatt.eta[1].isFlt = "1";
    const d = ctaTrainDepartures(doc).departures;
    expect(d[0].live).toBe(false);
    expect(d[1].live).toBe(false);
    expect(() => ctaTrainDepartures({ ctatt: { errCd: "101", errNm: "Invalid API key" } })).toThrow();
  });

  it("CTA Bus Tracker: never offers a trip id; delays and cancellations", () => {
    const d = ctaBusDepartures(ctaBusDoc);
    expect(d.length).toBe(2);
    expect(d[0]).toMatchObject({ route: "22", tripId: null, live: true, cancelled: false, serviceDate: "20261222" });
    expect(iso(d[0].time)).toBe("2026-12-23T02:11:00.000Z");
    const doc = structuredClone(ctaBusDoc) as any;
    doc["bustime-response"].prd[0].dyn = 1;
    doc["bustime-response"].prd[1].dly = true;
    const e = ctaBusDepartures(doc);
    expect(e[0]).toMatchObject({ cancelled: true, live: false });
    expect(e[1]).toMatchObject({ delayed: true, live: false });
    expect(ctaBusDepartures({ "bustime-response": { error: [{ msg: "No service scheduled" }] } })).toEqual([]);
    expect(() => ctaBusDepartures({ "bustime-response": { error: [{ msg: "Invalid API access key supplied" }] } })).toThrow();
  });

});

// ---- the handler: caching, sharing, back-off, staleness, limits, bad input ----

function fakeDeps(handler: (url: string) => Response | Promise<Response>) {
  const state = { now: Date.parse("2026-12-23T02:00:00Z"), calls: [] as string[] };
  const deps: Deps = {
    fetch: async (u) => { state.calls.push(u); return handler(u); },
    now: () => state.now,
    cache: null,
  };
  return { deps, state };
}

const env: TransitEnv = { MBTA_API_KEY: "test-mbta", CTA_TRAIN_KEY: "test-train", CTA_BUS_KEY: "test-bus" };
const get = (path: string, ip = "1.2.3.4") => new Request(`https://w.example${path}`, { headers: { "cf-connecting-ip": ip } });
const ok = (body: unknown) => new Response(JSON.stringify(body), { status: 200 });

describe("transit handler", () => {
  beforeEach(() => resetTransitState());

  it("caches for 20 s and then fetches again", async () => {
    const { deps, state } = fakeDeps(() => ok(mbtaTripDoc));
    const r1 = await handleTransit(get("/transit/v1/mbta/trip/80151650"), env, deps);
    expect(r1.headers.get("x-freeman-cache")).toBe("miss");
    state.now += 10_000;
    const r2 = await handleTransit(get("/transit/v1/mbta/trip/80151650"), env, deps);
    expect(r2.headers.get("x-freeman-cache")).toBe("hit");
    const body = (await r2.json()) as LiveReport;
    expect(body.ageSec).toBe(10);
    expect(body.stale).toBe(false);
    state.now += 11_000;
    await handleTransit(get("/transit/v1/mbta/trip/80151650"), env, deps);
    expect(state.calls.length).toBe(2);
    expect(state.calls[0]).toContain("filter%5Btrip%5D=80151650");
  });

  it("requests that arrive together share one upstream call", async () => {
    let release!: () => void;
    const gate = new Promise<void>((r) => (release = r));
    const { deps, state } = fakeDeps(async () => { await gate; return ok(ctaTrainDoc); });
    const a = handleTransit(get("/transit/v1/cta/train/40380"), env, deps);
    const b = handleTransit(get("/transit/v1/cta/train/40380"), env, deps);
    release();
    const [ra, rb] = await Promise.all([a, b]);
    expect(state.calls.length).toBe(1);
    expect(state.calls[0]).toContain("mapid=40380");
    expect([ra.headers.get("x-freeman-cache"), rb.headers.get("x-freeman-cache")].sort()).toEqual(["miss", "shared"]);
  });

  it("a dead feed gives an error, then backs off instead of hammering the agency", async () => {
    const { deps, state } = fakeDeps(() => { throw new TypeError("network down"); });
    const r1 = await handleTransit(get("/transit/v1/mbta/stop/place-dwnxg"), env, deps);
    expect(r1.status).toBe(502);
    state.now += 5_000;
    const r2 = await handleTransit(get("/transit/v1/mbta/stop/place-dwnxg"), env, deps);
    expect(r2.status).toBe(503);
    expect(state.calls.length).toBe(1);
    state.now += 11_000;
    await handleTransit(get("/transit/v1/mbta/stop/place-dwnxg"), env, deps);
    expect(state.calls.length).toBe(2);
  });

  it("serves the last good copy marked stale when the agency fails, and stops after 5 minutes", async () => {
    let up = true;
    const { deps, state } = fakeDeps(() => (up ? ok(mbtaTripDoc) : new Response("oops", { status: 500 })));
    await handleTransit(get("/transit/v1/mbta/trip/80151650"), env, deps);
    up = false;
    state.now += 130_000;
    const r = await handleTransit(get("/transit/v1/mbta/trip/80151650"), env, deps);
    const body = (await r.json()) as LiveReport;
    expect(r.status).toBe(200);
    expect(body.stale).toBe(true);
    expect(body.ageSec).toBe(130);
    state.now += 200_000;
    const r2 = await handleTransit(get("/transit/v1/mbta/trip/80151650"), env, deps);
    expect(r2.status).toBe(502); // the agency is still down, and the copy is too old to serve
  });

  it("bad data from an agency is an error, not an empty list", async () => {
    const { deps } = fakeDeps(() => new Response("<html>maintenance</html>", { status: 200 }));
    const r = await handleTransit(get("/transit/v1/cta/bus/1840?rt=22"), env, deps);
    expect(r.status).toBe(502);
    resetTransitState();
    const { deps: d2 } = fakeDeps(() => ok({ unexpected: true }));
    expect((await handleTransit(get("/transit/v1/cta/train/40380"), env, d2)).status).toBe(502);
  });

  it("Metra: the feed passes through unchanged, cached 30 s, with its age in headers", async () => {
    const feed = Uint8Array.from([0x0a, 0x04, 0x0a, 0x02, 0x32, 0x2e, 0x12, 0x00]);
    const { deps, state } = fakeDeps(() => new Response(feed));
    const e = { ...env, METRA_API_KEY: "test-metra" };
    const r1 = await handleTransit(get("/transit/v1/metra/tripupdates"), e, deps);
    expect(new Uint8Array(await r1.arrayBuffer())).toEqual(feed);
    expect(r1.headers.get("content-type")).toBe("application/x-protobuf");
    state.now += 25_000;
    const r2 = await handleTransit(get("/transit/v1/metra/tripupdates"), e, deps);
    expect(r2.headers.get("x-age-sec")).toBe("25");
    expect(r2.headers.get("x-freeman-cache")).toBe("hit");
    expect(state.calls).toEqual(["https://gtfspublic.metrarr.com/gtfs/public/tripupdates"]);
  });

  it("Metra: an HTML error page is not passed on as a feed", async () => {
    const { deps } = fakeDeps(() => new Response("<html>down</html>"));
    const r = await handleTransit(get("/transit/v1/metra/tripupdates"), { ...env, METRA_API_KEY: "test-metra" }, deps);
    expect(r.status).toBe(502);
  });

  it("an agency without a key says so (the app shows Scheduled)", async () => {
    const { deps, state } = fakeDeps(() => ok({}));
    expect((await handleTransit(get("/transit/v1/metra/tripupdates"), env, deps)).status).toBe(503);
    expect((await handleTransit(get("/transit/v1/cta/bus/1840"), {}, deps)).status).toBe(503);
    expect(state.calls.length).toBe(0);
  });

  it("refuses odd input before calling anyone", async () => {
    const { deps, state } = fakeDeps(() => ok({}));
    for (const p of [
      "/transit/v1/mbta/trip/..%2F..%2Fetc", "/transit/v1/cta/train/abc", "/transit/v1/amtrak/train/392",
      "/transit/v1/cta/bus/1840?rt=22%26key%3Dx", "/transit/v1/mbta/alerts", "/transit/v2/status", "/transit/v1/mbta/trip/1/2",
    ]) {
      const r = await handleTransit(get(p), env, deps);
      expect(r.status, p).toBeGreaterThanOrEqual(400);
    }
    expect((await handleTransit(new Request("https://w.example/transit/v1/status", { method: "POST" }), env, deps)).status).toBe(405);
    expect(state.calls.length).toBe(0);
  });

  it("limits each caller", async () => {
    const { deps } = fakeDeps(() => ok({}));
    let last = 0;
    for (let i = 0; i < 121; i++) last = (await handleTransit(get("/transit/v1/status", "9.9.9.9"), env, deps)).status;
    expect(last).toBe(429);
    expect((await handleTransit(get("/transit/v1/status", "8.8.8.8"), env, deps)).status).toBe(200);
  });

  it("caps upstream calls per service, serving stale data when it can", async () => {
    const { deps, state } = fakeDeps(() => ok(ctaTrainDoc));
    let allow = true;
    const e: TransitEnv = { ...env, TRANSIT_UPSTREAM_LOW: { limit: async () => ({ success: allow }) } };
    await handleTransit(get("/transit/v1/cta/train/40380"), e, deps);
    allow = false;
    state.now += 25_000;
    const r = (await (await handleTransit(get("/transit/v1/cta/train/40380"), e, deps)).json()) as LiveReport;
    expect(r.stale).toBe(true);
    expect((await handleTransit(get("/transit/v1/cta/train/41000"), e, deps)).status).toBe(503);
    expect(state.calls.length).toBe(1);
  });

  it("status shows which keys exist, never the keys", async () => {
    const r = await SELF.fetch("https://w.example/transit/v1/status");
    const text = await r.text();
    expect(r.status).toBe(200);
    expect(JSON.parse(text).metra.live).toBe(false);
    expect(text).not.toMatch(/[A-Za-z0-9]{20,}/);
  });
});
