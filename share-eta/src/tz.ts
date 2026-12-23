/**
 * Wall-clock times without an offset (CTA's "2026-12-22T19:53:40" and "20261222 19:58") to epoch
 * seconds, using the agency's IANA zone. Handles daylight-saving changes.
 */

const formatters = new Map<string, Intl.DateTimeFormat>();

function formatter(zone: string): Intl.DateTimeFormat {
  let f = formatters.get(zone);
  if (!f) {
    f = new Intl.DateTimeFormat("en-US", {
      timeZone: zone, hourCycle: "h23",
      year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit",
    });
    formatters.set(zone, f);
  }
  return f;
}

/** Offset of `zone` from UTC at an instant, in milliseconds (Chicago in winter: -6 h). */
export function zoneOffsetMs(epochMs: number, zone: string): number {
  const p: Record<string, number> = {};
  for (const part of formatter(zone).formatToParts(new Date(epochMs))) {
    if (part.type !== "literal") p[part.type] = Number(part.value);
  }
  const asUTC = Date.UTC(p.year, p.month - 1, p.day, p.hour === 24 ? 0 : p.hour, p.minute, p.second);
  return asUTC - Math.floor(epochMs / 1000) * 1000;
}

/**
 * Epoch seconds for a local wall-clock time in `zone`. In the autumn repeated hour the earlier
 * instant is used; a time inside the spring-forward gap moves forward by the gap.
 */
export function localToEpoch(y: number, mo: number, d: number, h: number, mi: number, s: number, zone: string): number {
  const wall = Date.UTC(y, mo - 1, d, h, mi, s);
  // Two candidate offsets: the ones in force a day either side cover every change.
  const a = zoneOffsetMs(wall - 864e5, zone);
  const b = zoneOffsetMs(wall + 864e5, zone);
  const candidates = [wall - a, wall - b].filter((t) => wall - zoneOffsetMs(t, zone) === t);
  if (candidates.length) return Math.min(...candidates) / 1000;
  // In the gap: neither works, so the clock jumped over this time. Reading it with the offset in
  // force before the jump moves it forward by the gap (02:30 -> 03:30 when clocks spring forward).
  return (wall - Math.min(a, b)) / 1000;
}

/**
 * Parses "YYYY-MM-DDTHH:MM:SS", "YYYYMMDD HH:MM" or "YYYYMMDD HH:MM:SS" in `zone`.
 * Returns null for anything else.
 */
export function parseLocal(text: string | null | undefined, zone: string): number | null {
  if (!text) return null;
  let m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$/.exec(text.trim());
  if (!m) m = /^(\d{4})(\d{2})(\d{2}) (\d{2}):(\d{2})(?::(\d{2}))?$/.exec(text.trim());
  if (!m) return null;
  const [y, mo, d, h, mi, s] = [m[1], m[2], m[3], m[4], m[5], m[6] ?? "0"].map(Number);
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 59) return null;
  return localToEpoch(y, mo, d, h, mi, s, zone);
}

/** ISO-8601 with an offset (MBTA, Amtraker) to epoch seconds; null if missing or bad. */
export function parseISO(text: string | null | undefined): number | null {
  if (!text) return null;
  if (!/[zZ]|[+-]\d{2}:?\d{2}$/.test(text)) return null; // no offset: refuse to guess the zone
  const t = Date.parse(text);
  return Number.isFinite(t) ? Math.round(t / 1000) : null;
}
