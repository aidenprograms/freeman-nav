import { env, SELF, runDurableObjectAlarm } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { validateUpdate } from "../src/index";

const BASE = "https://eta.example";

async function createTrip(destName = "Home") {
  const r = await SELF.fetch(`${BASE}/api/trip`, { method: "POST", body: JSON.stringify({ destName }) });
  expect(r.status).toBe(201);
  return (await r.json()) as { tripId: string; writeToken: string; viewerUrl: string };
}

function update(tripId: string, token: string, body: Record<string, unknown>) {
  return SELF.fetch(`${BASE}/api/trip/${tripId}/update`, {
    method: "POST",
    headers: { authorization: `Bearer ${token}` },
    body: JSON.stringify(body),
  });
}

const point = { lat: 42.3736, lon: -71.1097, heading: 90, speedMph: 28, etaEpoch: Math.floor(Date.now() / 1000) + 900, remainingMiles: 4.2 };

describe("shared ETA", () => {
  it("creates a trip with an unguessable id and viewer url", async () => {
    const t = await createTrip();
    expect(t.tripId).toMatch(/^[A-Za-z0-9_-]{22}$/);
    expect(t.writeToken.length).toBeGreaterThanOrEqual(40);
    expect(t.viewerUrl).toBe(`${BASE}/t/${t.tripId}`);
  });

  it("accepts updates with the right token and serves public state", async () => {
    const t = await createTrip("Grays Hall");
    expect((await update(t.tripId, t.writeToken, point)).status).toBe(200);
    const s = (await (await SELF.fetch(`${BASE}/api/trip/${t.tripId}/state`)).json()) as Record<string, unknown>;
    expect(s.status).toBe("active");
    expect(s.destName).toBe("Grays Hall");
    expect(s.lat).toBe(point.lat);
    expect(s.etaEpoch).toBe(point.etaEpoch);
    expect(JSON.stringify(s)).not.toContain(t.writeToken);
  });

  it("rejects a wrong or missing token", async () => {
    const t = await createTrip();
    const other = await createTrip();
    expect((await update(t.tripId, other.writeToken, point)).status).toBe(401);
    const r = await SELF.fetch(`${BASE}/api/trip/${t.tripId}/update`, { method: "POST", body: JSON.stringify(point) });
    expect(r.status).toBe(401);
  });

  it("rejects invalid bodies and too-fast updates", async () => {
    const t = await createTrip();
    expect((await update(t.tripId, t.writeToken, { lat: 999, lon: 0, etaEpoch: 1 })).status).toBe(400);
    expect((await update(t.tripId, t.writeToken, point)).status).toBe(200);
    expect((await update(t.tripId, t.writeToken, point)).status).toBe(429);
  });

  it("ending a trip drops the location and shows arrived", async () => {
    const t = await createTrip();
    await update(t.tripId, t.writeToken, point);
    const e = await SELF.fetch(`${BASE}/api/trip/${t.tripId}/end`, { method: "POST", headers: { authorization: `Bearer ${t.writeToken}` } });
    expect(e.status).toBe(200);
    const s = (await (await SELF.fetch(`${BASE}/api/trip/${t.tripId}/state`)).json()) as Record<string, unknown>;
    expect(s.status).toBe("arrived");
    expect(s.lat).toBeNull();
    expect(s.lon).toBeNull();
    expect((await update(t.tripId, t.writeToken, { ...point })).status).toBe(409);
  });

  it("deletes everything when the alarm fires (expiry)", async () => {
    const t = await createTrip();
    await update(t.tripId, t.writeToken, point);
    const stub = env.TRIPS.get(env.TRIPS.idFromName(t.tripId));
    expect(await runDurableObjectAlarm(stub)).toBe(true);
    expect((await SELF.fetch(`${BASE}/api/trip/${t.tripId}/state`)).status).toBe(404);
  });

  it("serves the viewer page only for valid ids, with noindex", async () => {
    const t = await createTrip();
    const r = await SELF.fetch(`${BASE}/t/${t.tripId}`);
    expect(r.status).toBe(200);
    expect(r.headers.get("x-robots-tag")).toContain("noindex");
    const html = await r.text();
    expect(html).toContain(JSON.stringify(t.tripId));
    expect((await SELF.fetch(`${BASE}/t/<script>`)).status).toBe(404);
    expect((await SELF.fetch(`${BASE}/t/short`)).status).toBe(404);
  });

  it("unknown trips are 404", async () => {
    expect((await SELF.fetch(`${BASE}/api/trip/AAAAAAAAAAAAAAAAAAAAAA/state`)).status).toBe(404);
  });

  it("validateUpdate cleans names and bounds numbers", () => {
    const u = validateUpdate({ ...point, destName: "  Home\u0007 ", heading: 999 });
    expect(u?.destName).toBe("Home");
    expect(u?.heading).toBeNull();
    expect(validateUpdate({ lat: 1, lon: 1 })).toBeNull();
  });
});
