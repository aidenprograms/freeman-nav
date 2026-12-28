/** The page a friend opens from the text. One file; polls the trip state every 10 s. */
export function viewerHtml(tripId: string): string {
  // tripId is validated against /^[A-Za-z0-9_-]{22}$/ before this is called.
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="robots" content="noindex, nofollow">
<title>Live ETA · CorpseGPS</title>
<link rel="stylesheet" href="https://unpkg.com/maplibre-gl@4.7.1/dist/maplibre-gl.css">
<style>
  :root { color-scheme: light dark; --fg:#111; --muted:#6b6b70; --card:rgba(255,255,255,.86); --accent:#0a84ff; --ok:#30a14e; }
  @media (prefers-color-scheme: dark) { :root { --fg:#f2f2f7; --muted:#a1a1a8; --card:rgba(28,28,30,.86); } }
  html, body { margin:0; height:100%; font-family:-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif; color:var(--fg); }
  #map { position:fixed; inset:0; }
  .card { position:fixed; left:12px; right:12px; bottom:calc(12px + env(safe-area-inset-bottom)); padding:16px 18px;
          border-radius:20px; background:var(--card); backdrop-filter:blur(20px); -webkit-backdrop-filter:blur(20px);
          box-shadow:0 8px 30px rgba(0,0,0,.18); max-width:520px; margin:0 auto; }
  .eta { font-size:40px; font-weight:700; letter-spacing:-.5px; line-height:1.05; }
  .sub { color:var(--muted); font-size:15px; margin-top:4px; }
  .dest { font-size:17px; font-weight:600; margin-bottom:6px; }
  .brand { color:var(--muted); font-size:12px; margin-top:10px; }
  .arrived { color:var(--ok); }
  .ended { font-size:24px; line-height:1.2; overflow-wrap:anywhere; }
  .car { width:22px; height:22px; border-radius:50%; background:var(--accent); border:3px solid #fff; box-shadow:0 0 0 2px rgba(10,132,255,.35); }
  .gone { position:fixed; inset:0; display:flex; align-items:center; justify-content:center; text-align:center; padding:24px; font-size:18px; }
</style>
</head>
<body>
<div id="map"></div>
<div class="card" id="card">
  <div class="dest" id="dest">Loading…</div>
  <div class="eta" id="eta"></div>
  <div class="sub" id="sub"></div>
  <div class="brand">Shared from CorpseGPS</div>
</div>
<script src="https://unpkg.com/maplibre-gl@4.7.1/dist/maplibre-gl.js"></script>
<script>
(function () {
  var TRIP = ${JSON.stringify(tripId)};
  var map = null, marker = null, timer = null, first = true;
  function $(id) { return document.getElementById(id); }
  function clock(epoch) { return new Date(epoch * 1000).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }); }
  function ago(ms) { var s = Math.max(0, Math.round((Date.now() - ms) / 1000)); return s < 60 ? s + "s ago" : Math.round(s / 60) + " min ago"; }
  function gone() {
    clearInterval(timer);
    document.body.innerHTML = '<div class="gone">This trip link has expired.</div>';
  }
  function ensureMap(lat, lon) {
    if (map || typeof maplibregl === "undefined") return;
    map = new maplibregl.Map({ container: "map", style: "https://tiles.openfreemap.org/styles/liberty",
                               center: [lon, lat], zoom: 14, attributionControl: { compact: true } });
    var el = document.createElement("div"); el.className = "car";
    marker = new maplibregl.Marker({ element: el }).setLngLat([lon, lat]).addTo(map);
  }
  function render(s) {
    var over = s.status !== "active", when = s.arrivedAt || s.endedAt;
    $("dest").textContent = s.destName ? (s.status === "ended" ? "Trip to " : "Heading to ") + s.destName : over ? "" : "On the way";
    if (over) {
      $("eta").textContent = s.headline;
      $("eta").className = "eta " + s.status;
      $("sub").textContent = when ? "at " + clock(when / 1000) : "";
      if (marker) marker.remove();
      clearInterval(timer);
      return;
    }
    if (s.etaEpoch) {
      var mins = Math.max(0, Math.round((s.etaEpoch * 1000 - Date.now()) / 60000));
      $("eta").textContent = clock(s.etaEpoch);
      var bits = [mins + " min"];
      if (s.remainingMiles != null) bits.push(s.remainingMiles.toFixed(1) + " mi");
      if (s.updatedAt) bits.push("updated " + ago(s.updatedAt));
      $("sub").textContent = bits.join(" · ");
    }
    if (s.lat != null && s.lon != null) {
      ensureMap(s.lat, s.lon);
      if (marker) marker.setLngLat([s.lon, s.lat]);
      if (map && !first) map.easeTo({ center: [s.lon, s.lat], duration: 800 });
      first = false;
    }
  }
  function poll() {
    fetch("/api/trip/" + TRIP + "/state", { cache: "no-store" })
      .then(function (r) { if (r.status === 404) { gone(); return null; } return r.json(); })
      .then(function (s) { if (s) render(s); })
      .catch(function () {});
  }
  poll();
  timer = setInterval(poll, 10000);
})();
</script>
</body>
</html>`;
}
