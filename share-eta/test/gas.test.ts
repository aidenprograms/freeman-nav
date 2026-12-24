import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { DAY_LIMIT, MONTH_LIMIT, handleGas, quotaDay, toStations, type GasEnv } from "../src/gas";

const TOKEN = "test-app-token-0123456789";
const base = () => ({ ...(env as unknown as GasEnv), GOOGLE_PLACES_KEY: "fake-key", GAS_APP_TOKEN: TOKEN, GAS_CLIENT_LIMIT: undefined });

function req(body: unknown, token = TOKEN, path = "/gas/v1/search") {
  return new Request(`https://x.test${path}`, {
    method: body === undefined ? "GET" : "POST",
    headers: { "x-freeman-app": token, "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

const googleDoc = {
  places: [
    { id: "a", displayName: { text: "Mobil" }, location: { latitude: 42.37, longitude: -71.12 }, currentOpeningHours: { openNow: true },
      fuelOptions: { fuelPrices: [
        { type: "REGULAR_UNLEADED", price: { currencyCode: "USD", units: "3", nanos: 990000000 }, updateTime: "2026-12-24T01:00:00Z" },
        { type: "DIESEL", price: { currencyCode: "USD", units: "0", nanos: 10000000 }, updateTime: "2026-12-24T01:00:00Z" },   // impossible
      ] } },
    { id: "b", displayName: { text: "Shell" }, location: { latitude: 42.38, longitude: -71.13 } },
  ],
  routingSummaries: [{ legs: [{ duration: "240s", distanceMeters: 3100 }] }, {}],
};

function fakeGoogle(calls: { url: string; init?: RequestInit }[], status = 200) {
  return (async (url: string, init?: RequestInit) => {
    calls.push({ url, init });
    return new Response(status === 200 ? JSON.stringify(googleDoc) : '{"error":{"message":"API key fake-key not valid"}}', { status });
  }) as unknown as typeof fetch;
}

describe("gas endpoint", () => {
  it("refuses callers without the app's token", async () => {
    const calls: { url: string }[] = [];
    const r = await handleGas(req({ mode: "nearby", lat: 42.37, lon: -71.12 }, "wrong-token-0123456789xx"), base(), fakeGoogle(calls));
    expect(r!.status).toBe(401);
    const none = await handleGas(req({ mode: "nearby", lat: 42.37, lon: -71.12 }, ""), base(), fakeGoogle(calls));
    expect(none!.status).toBe(401);
    expect(calls.length).toBe(0);
  });

  it("asks Google for only the fields the app shows, and reads the prices", async () => {
    const calls: { url: string; init?: RequestInit }[] = [];
    const r = await handleGas(req({ mode: "route", polyline: "abcdefgh", origin: { lat: 42.37, lon: -71.12 } }), base(), fakeGoogle(calls));
    expect(r!.status).toBe(200);
    expect(calls[0].url).toBe("https://places.googleapis.com/v1/places:searchText");
    const h = new Headers(calls[0].init!.headers);
    expect(h.get("X-Goog-FieldMask")).toBe(
      "places.id,places.displayName,places.location,places.fuelOptions,places.currentOpeningHours.openNow,places.formattedAddress,routingSummaries");
    const d: any = await r!.json();
    expect(d.stations[0].prices.regular.price).toBe(3.99);
    expect(d.stations[0].prices.diesel).toBeUndefined();   // 1 cent a gallon is dropped
    expect(d.stations[0].routeSec).toBe(240);
    expect(d.stations[1].prices).toEqual({});
  });

  it("uses Nearby Search with a capped radius", async () => {
    const calls: { url: string; init?: RequestInit }[] = [];
    await handleGas(req({ mode: "nearby", lat: 38.41, lon: -87.76, radiusM: 900_000 }), base(), fakeGoogle(calls));
    expect(calls[0].url).toBe("https://places.googleapis.com/v1/places:searchNearby");
    const body = JSON.parse(calls[0].init!.body as string);
    expect(body.locationRestriction.circle.radius).toBe(50_000);
    expect(body.includedTypes).toEqual(["gas_station"]);
  });

  it("stops at 30 searches a day, across both kinds", async () => {
    const calls: { url: string }[] = [];
    const now = Date.parse("2026-12-24T18:00:00Z");
    for (let i = 0; i < DAY_LIMIT; i++) {
      const body = i % 2 ? { mode: "nearby", lat: 42.3, lon: -71.1 } : { mode: "route", polyline: "abcdefgh", origin: { lat: 42.3, lon: -71.1 } };
      const r = await handleGas(req(body), base(), fakeGoogle(calls), now);
      expect(((await r!.json()) as any).limited).toBeUndefined();
    }
    const over: any = await (await handleGas(req({ mode: "nearby", lat: 42.3, lon: -71.1 }), base(), fakeGoogle(calls), now))!.json();
    expect(over.limited).toBe(true);
    expect(calls.length).toBe(DAY_LIMIT);
    // The next Pacific day has room again.
    const next: any = await (await handleGas(req({ mode: "nearby", lat: 42.3, lon: -71.1 }), base(), fakeGoogle(calls), now + 86_400_000))!.json();
    expect(next.limited).toBeUndefined();
    const u: any = await (await handleGas(req(undefined, TOKEN, "/gas/v1/usage"), base(), fakeGoogle(calls), now + 86_400_000))!.json();
    expect(u).toMatchObject({ day: 1, month: DAY_LIMIT + 1, dayLimit: 30, monthLimit: 900 });
  });

  it("stops at 900 a month", async () => {
    expect(MONTH_LIMIT).toBe(900);
    const calls: { url: string }[] = [];
    // 30 a day for 30 days fills October; October 31 is refused even though its day count is 0.
    for (let day = 1; day <= 30; day++) {
      const now = Date.parse(`2026-10-${String(day).padStart(2, "0")}T18:00:00Z`);
      for (let i = 0; i < DAY_LIMIT; i++) await handleGas(req({ mode: "nearby", lat: 42.3, lon: -71.1 }), base(), fakeGoogle(calls), now);
    }
    expect(calls.length).toBe(900);
    const d: any = await (await handleGas(req({ mode: "nearby", lat: 42.3, lon: -71.1 }), base(), fakeGoogle(calls),
      Date.parse("2026-10-31T18:00:00Z")))!.json();
    expect(d).toMatchObject({ limited: true, day: 0, month: 900 });
  });

  it("never passes Google's error text to the phone", async () => {
    const r = await handleGas(req({ mode: "nearby", lat: 42.3, lon: -71.1 }), base(), fakeGoogle([], 403));
    const text = await r!.text();
    expect(r!.status).toBe(502);
    expect(text).not.toContain("fake-key");
  });

  it("refuses bad requests without spending a search", async () => {
    const calls: { url: string }[] = [];
    for (const b of [{ mode: "nearby", lat: 200, lon: 0 }, { mode: "route", polyline: "", origin: { lat: 1, lon: 1 } }, { mode: "other" }]) {
      expect((await handleGas(req(b), base(), fakeGoogle(calls)))!.status).toBe(400);
    }
    expect(calls.length).toBe(0);
  });

  it("without a key, says limited and calls nobody", async () => {
    const calls: { url: string }[] = [];
    const d: any = await (await handleGas(req({ mode: "nearby", lat: 42.3, lon: -71.1 }), { ...base(), GOOGLE_PLACES_KEY: undefined }, fakeGoogle(calls)))!.json();
    expect(d.limited).toBe(true);
    expect(calls.length).toBe(0);
  });

  it("uses Google's Pacific day for the count", () => {
    expect(quotaDay(Date.parse("2026-12-24T07:59:00Z")).day).toBe("2026-12-23");
    expect(quotaDay(Date.parse("2026-12-24T08:01:00Z")).day).toBe("2026-12-24");
  });

  it("reads stations with no location as unusable", () => {
    expect(toStations({ places: [{ id: "x", displayName: { text: "No place" } }] })).toEqual([]);
  });
});
