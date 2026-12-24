# PROGRESS: Freeman Nav

## Waiting on Aiden (morning of 2026-12-20)
1. Update to **1.0.4** in AltStore. On Wi-Fi, keep it open while the highways file (155 MB) downloads, then try a state pack in Settings -> State packs. The old road data stays on the phone and in use.
2. ~~Parked Share ETA test~~: passed on 1.0.4 (2026-12-20): share button, pre-filled text, live map with car and ETA, "Trip ended at <place>" after ending early.
3. Try **1.0.6**: Settings -> Voice -> Record a voice pack. Record a few phrases, quit the app, and check they are still there. Or, when the WAVs are ready: `python3 scripts/build_voicepack.py FOLDER --name "Narrator v1"`, then the listening check in `voice/qa.html` (**HUMAN GATE**), then import in Settings.
4. Test drive (**HUMAN GATE**, step 7).
5. After testing 1.0.4: say whether to retire `roads-latest` (the old `roads.sqlite`). It stays live until then.

## Starting state (written in the Claude app, 2026-12-19)

Everything below exists in this folder. "Tested" means the tests ran and passed. "Not compiled" means the code was written without Apple's tools and has never been built.

| Part | Where | Status |
|---|---|---|
| Guidance engine (instruction parser, step tracker, off-route, announcement timing, phrase tokens, street-name normalizer) | `NavCore/` | **Tested.** 34 XCTest cases pass on Linux (Swift 6.1), including simulated drives: city turns, chained turns, missed turn → off-route, reroute, GPS jitter (5 seeds), tunnel gap, highway exit tiers, roundabout, parking-lot start |
| Map matcher, lane advisor, speed-limit resolver | `NavCore/Sources/NavCore/Roads/` | **Tested** (in the same 34) |
| OSM road database pipeline | `data/` | **Tested.** 6 pytest cases on a sample map file. Also built from the real MA/IL extracts and checked by `data/check_real_db.py` |
| Shared-ETA server | `share-eta/` | **Tested.** 9 Vitest cases in the real Workers runtime; type check clean. **Deployed** 2026-12-20 |
| iOS app (map, search, favorites, route preview with Look Around, turn-by-turn screen, lane strip, speed sign, rerouting, ETA refresh, share ETA, settings, debug log, road DB download) | `ios/` | **Runs on Aiden's phone** (map, search and road download confirmed). Turn-by-turn not yet driven |
| CI | `.github/workflows/` | **Working.** All three workflows are green |
| SideStore source generator | `scripts/update_sidestore_source.py` | Tested locally |
| App icon | `ios/App/Assets.xcassets` | Done |

## Phase log

### Phase 1: repo and CI (2026-12-19)
- **Built:** public repo `aidenprograms/freeman-nav`; release `v1.0.1` with `FreemanNav.ipa`; `sidestore/source.json`.
- **Tested:** all four Tests jobs are green (34 NavCore tests on Linux and macOS, 6 pipeline, 9 Worker). The iOS app compiled on its first CI run with no code changes.
- **Fixed:** the Linux job now uses the Swift preinstalled on `ubuntu-24.04` (`setup-swift` doesn't support Ubuntu 26.04); `share-eta/package-lock.json` was out of sync for `npm ci`.
- **Phone install (2026-12-20):** Aiden installed 1.0.1 with **AltStore Classic** (not SideStore) and confirmed the map, search and road data work. `source.json` now has `appPermissions`, read from the built app by CI; that CI path ran for the first time on 1.0.2 and worked.

### Phase 2: road database (2026-12-19)
- **Built:** `roads.sqlite` from the real MA and IL extracts, on the `roads-latest` release (1,883,743 segments, 270 MB). Dropped two unused node-id indexes to get it down from 319 MB; no roads removed.
- **Tested:** `data/check_real_db.py` (7 checks on known roads) passes and now runs before every publish.
- **Left:** the Indiana half of the Mount Carmel circle has no data, because only MA and IL are in `config/regions.yaml`. Adding `indiana` is Aiden's call; it will make the database larger, and the publish check fails above 300 MB.

### Phase 5: Shared ETA (2026-12-20)
- **Built:** `freeman-eta` deployed at `https://freeman-eta.freeman-nav-share-eta.workers.dev`; `ETA_SERVER_URL` repo variable set; app 1.0.2 built with it.
- **Tested:** 9 Worker tests; a scripted trip on the live server (updates, wrong token, viewer page, arrival). The 30-minute idle expiry check passed too.
- **Left:** Aiden updates to 1.0.2 and tries Share ETA from the phone.

### Phase 5 follow-up: trips that end early (2026-12-20)
- **Built:** the shared link says "Arrived ✓" only if guidance reported arrival or the car is within 75 m of the destination. Otherwise it says "Trip ended at/near <place>", using the closest place within 50 m, else the street address. Only that label is stored, never coordinates.
- **Tested:** 7 new Worker tests, 8 new NavCore tests (`TripEndTests`), and the page in a browser. The MapKit lookup only runs on a phone, so it hasn't been tried.
- **Decision:** the route's end point counts as the destination too, because a big place's map pin can be far from where its route stops.
- **Decision:** the place lookup gives up after 8 s and sends plain "Trip ended", so a slow lookup can't keep the location online.
- **Released:** server deployed and checked live; app 1.0.3.

### Phase 6, app side: voice pack (2026-12-20)
- **Built:** `scripts/build_voicepack.py` (WAV folder -> `voice/out/voicepack.zip`, 12% faster with pitch kept), Settings -> Import Voice Pack, `VoicePackNarrator`, `voice/qa.html`, `voice/VOICEPACK_FORMAT.md`, and the recording lists `voice/phrases_priority.csv` (244 rows) and `voice/streets.csv` (29,843 rows). Both lists come from `scripts/export_voice_lists.py`.
- **Tested:** NavCore and Python tests in CI. A fake pack made outside the repo with the Mac's voice went through the builder, the app's importer (run on the Mac; five broken packs rejected) and the listening page. Playback on a phone is untested.
- **Decisions:**
  - One bad clip rejects the whole pack and keeps the old one. Missing phrases are allowed and counted in Settings.
  - Two phrases sharing one file is an error, because "left" could then play for "right".
  - Clips are scheduled with `AVAudioPlayer` on the audio clock instead of `AVQueuePlayer`, so the 60 ms gaps are exact.
  - Silence in the WAVs is reported but not cut unless `--trim-silence` is given.
  - A trip keeps the voice it started with.
  - New dependency: ZIPFoundation 0.9.19 (MIT), because iOS has no public unzip API.
- **Street directions (done later the same day):** Apple says "I-93 N", OSM only "I 93", so `scripts/export_voice_lists.py` adds the direction after each route number. One- and two-digit Interstates and US routes get their two directions (odd = north/south, even = east/west); other routes get all four, because state routes don't follow that rule. 260 rows added, 30,103 in total.
- **Released:** app 1.0.3.
- **Left:** the WAVs, then the **HUMAN GATE** listening check in `voice/qa.html`, then import on the phone.

### Road-data expansion (2026-12-20)
- **Built:** release `roads-v2` (`build-road-packs.yml`, monthly): highways for 26 areas (155 MB), one full pack per state (2-126 MB) and `roads-index.json`. App: `RoadLibrary`, `RoadFiles`, Settings -> State packs, updates, resumed downloads, SHA-256 check.
- **`roads-latest` is unchanged** and still rebuilt monthly; app 1.0.3 and older use it.
- **Tested:** every row of every file is compared with the source before publishing. On the Mac, the app's own code gave the same roads as the old format at 20,000 places and the same limit at 3,000 Boston spots, and downloaded, verified, reloaded and removed files from the live release. Not yet tried on a phone.
- **Decisions:**
  - The phone keeps using its old `roads.sqlite` next to the new files, because the highways file alone would lose the local streets. Swipe to remove it in Settings.
  - With only highways known, a road must be within 12 m (normally 25 m), so a frontage road doesn't get the highway's limit. Between 12 m and 25 m it shows nothing.
  - Downloads run only while the app is open. Cellular is off unless switched on in Settings.
  - If any state fails to build, nothing is published and the previous month's files stay.
- **Known issue:** some GitHub machines can't reach Geofabrik, so a run may need "Re-run failed jobs" (5 of 26 states on the first try).

### Record your own voice pack (2026-12-22, app 1.0.6; the 1.0.5 build never ran because no Mac machine was free)
- **Built:** Settings -> Voice -> Record a voice pack: room check, the 244 phrases one at a time (directions first), playback and re-recording, progress saved after every take, a left/right check, and the pack built on the phone and switched to. The "Street names" setting chooses between the iPhone voice (default) and leaving them out, for any pack.
- **Recording rules (NavCore `TakeAnalyzer`):** room quiet at -60 dBFS or below, warns up to -50, blocks above that; silence trimmed to 50 ms at each end; speech leveled to -20 dBFS with peaks at -3 dBFS or lower; warnings for clipping, too quiet (under -40 dBFS), speech within 80 ms of either end, no speech, and lengths far from the text. Recorded in iOS "measurement" mode, so automatic gain doesn't change levels.
- **Left/right gate (NavCore `RecordingProgress`):** 19 phrases (every left, right, keep and exit phrase, plus both "destination is on the ..." lines) must each be played and confirmed. On-device speech recognition also checks them: hearing the wrong side blocks the pack; not hearing the side only warns, because your listening decides. A new take clears its confirmation and its check.
- **Tested:** 10 new NavCore tests on synthetic audio, plus new street-name tests, all passing in CI. On the Mac, the phone's own builder code turned 244 takes from the Mac's voice into a pack that the importer accepted, with or without the speed-up; every clip came out at -20 dBFS. Recording, recognition and the screens are untested until they run on a phone.
- **Decisions:**
  - Recordings are kept out of iCloud backups, so deleting the app deletes them.
  - "Wrong" deletes the take.
  - Recording is off during a trip.
  - Pack clips are AAC inside a compressed zip, because Apple's writer pads each file with about 60 KB.
  - The speed-up is on by default.
  - "Export my voice pack" shares the built zip only if you tap it.

### Release 1 of 3: visual redesign (2026-12-22)
- **Built (app layer only):**
  - `ios/App/Design/Theme.swift`: spacing, concentric continuous corners, colors and glass. iOS 26 uses `glassEffect`/`GlassEffectContainer`; iOS 17-25 uses system materials; Reduce Transparency gets opaque surfaces.
  - `ios/App/Map/DrivingCamera.swift`: tilted 3D camera that follows heading, zooms with speed, tightens before turns and keeps the car in the lower third, with movement smoothed between GPS fixes. Panning stops following and shows Recenter.
  - Route with an outline, round ends, a dimmed driven part and a marker at the next turn. Tappable time labels on every route in the preview. Muted map with no points of interest while driving.
  - New search sheet (system glass, no custom background), favorites, route card, turn banner with lanes, "Then" pill, speed sign and current speed, trip bar, arrival card, recorder and settings.
- **NavCore:** behavior unchanged. Added public initializers to `LaneInfo`, `LaneGuidance` and `SpeedLimitResult` so the app's sample data can build them.
- **Screenshots:** `.github/workflows/screenshots.yml` runs `scripts/take_screenshots.sh`. It opens each main screen with sample data (`ios/App/Debug/Demo.swift`, debug builds only) in an iPhone 17 Pro simulator, light and dark, plus the largest text size.
- **Decisions:**
  - The turn banner is solid sign green, not glass, so it stays readable in sunlight.
  - The route is blue and the brand color green, so the route doesn't blend into parks.
  - An estimated speed limit has a dashed gray border, a "~" and the word ESTIMATE.
- **Screenshot review:** three rounds. Fixed: the car was off screen, the estimated sign overflowed, the arrival screen still showed the turn banner, route labels overlapped, green text was too dark at night, the recorder's "left"/"right" was smaller than the rest of the phrase, the trip bar was cramped at large text, the next turn hid under the banner, and route rows were cut off at large text.
- **Known limits:** at the largest text sizes the route card shows only the chosen route; the others are still tappable on the map. Map tiles in the simulator are Apple's, so they can differ slightly from a phone.
- **CI:** GitHub's Apple-silicon macOS machines were short on 2026-12-22, and runs were cancelled before they started. All macOS jobs now run on `macos-15-intel`, a separate free pool. They are slower but start right away. Switch back to `macos-latest` when that pool recovers.

### Release 2 of 3: tolls and travel modes (2026-12-23, app 1.0.8)
- **Safety fix (affects every release up to 1.0.7):** MapKit's step polyline is the road *leading up to* that step's maneuver, which happens at the polyline's **end**. NavCore assumed the start. The effect: each maneuver was placed one turn early, and the left/right check compared it with the previous turn's angle, so it could flip sides. Example: "Turn left onto Brookline Ave" became a right.
  - **Found** by saving route data from the screenshot job (`Demo.dumpRoute`) and comparing bearings with real Boston streets. "Turn right onto Berkeley St" came with 839 m of Beacon St, and the next 62 m step was Berkeley St itself.
  - **Fixed** with `NavRoute.fromMapKit`, which the app now uses. `MapKitStepsTests` came first: synthetic routes shaped like the Boston ones, with no Apple data in the repo.
  - **Checked** on three real routes (39 steps): 0 side corrections and 0 shape-only guesses. Before the fix: 3 flipped sides and 7 guesses.
- **Walking wording:** "Take a left/right", "Take a slight … turn", "Walk over the bridge, …" and "Proceed to the route" are now parsed.
- **Tolls:**
  - An Avoid Tolls setting plus a per-trip switch on the route card.
  - `TollAdvice` compares the fastest route with the fastest toll-free one ("Avoiding tolls adds 6 min"). If there's no toll-free route, the card warns, and so does the trip bar during the trip.
  - Reroutes keep the trip's choice. Routes with tolls get a "Tolls" tag.
- **Modes:** a Drive / Walk / Ride picker with each mode's time. Transit is hidden until release 3.
- **Walking:**
  - Uses `GuidanceConfig.walking`: one "In 300 feet" heads-up, then the turn said about 20 m before the corner.
  - Off-route uses wider heading tolerance and time away from the route. An implausible forward jump in GPS position (a noisy fix near a corner) is held back unless three fixes agree.
  - No lanes, speed limits or speed display. Location runs in fitness mode.
  - Tested by `SimulatedWalkTests`: noisy GPS, no heading, waiting at a crosswalk, going the wrong way, GPS gaps, running.
- **Ride:** opens Uber's universal link (`m.uber.com/ul/?action=setPickup…`, Uber developer docs) or Lyft's `lyft://ridetype?id=lyft&destination[…]` (as built by Lyft's own iOS SDK). The Lyft link falls back to the App Store. No prices, no pickup times, no API keys.
- **Also:** the turn banner never shows Apple's raw text when it mentions a side. It shows the parsed maneuver, so the words can't contradict the arrow. The route card scrolls at the largest text sizes. Alternate-route labels that would overlap are dropped.
- **Decisions:**
  - Ride shows the driving time as "~N min" and nothing about price.
  - Walking keeps the last-used mode for the next destination.
  - With Avoid Tolls on, the card lists only toll-free routes.

### Transit, part 1 (2026-12-23, app 1.0.9)
- **Trip planning:** Transitous (MOTIS 2) `/api/v5/plan` and `/api/v5/stoptimes`, called from the phone with `User-Agent: FreemanNav/<version> (+repo URL)`. The route card and trip screen link to transitous.org/sources and OpenStreetMap. Leave now / Depart at / Arrive by.
- **Live times, always matched by trip id** (`LiveOverlay`; anything unmatched or older than its source's limit shows "Scheduled"):
  - Transitous's own `realTime` flag (MBTA, Metro St. Louis, Amtrak and others).
  - MBTA V3 through the Worker: fills gaps, track numbers, alerts. Worker cache 20 s.
  - Pace: its public GTFS-realtime feed, fetched by the phone at most once a minute (no key; license allows redistribution; the Pace name and logo are not used).
  - Metra: through the Worker only (its license). **Shows Scheduled until the key is set:** `cd share-eta && npx wrangler secret put METRA_API_KEY` turns it on with no app update.
  - Amtraker: one train at a time, only when Transitous has no live time, labeled "Live (unofficial)". Settings → Transit turns it off.
  - CTA: Train Tracker and Bus Tracker through the Worker, shown as live arrivals at the boarding stop. Their run numbers don't match CTA's GTFS trip ids, so CTA times are never attached to a planned trip.
- **Trip arrival** (`TransitItinerary.expectedArrival`) is the last ride's live arrival plus the walk after it, and is Live only while that ride's time is.
- **Refreshing:** every 30 s, only while a transit screen is open; identical requests share one call; a failing server is left alone 30 s → 5 min.
- **Screens:** Transit in the mode picker; trip options with line colors, Live/Scheduled tags, delays, transfer and cancellation warnings; the step-by-step trip (walking steps, track, stops, alerts, agency notices); Nearby departures (tram button next to Settings), with favorites and recent transit destinations; shared ETA for transit trips. "Open in Apple Maps" when there's no plan or a service fails.
- **Worker** (`share-eta/src/transit.ts`): keyed feeds only, 120 requests/min per client, upstream rate limits, last good answer kept 5 minutes then an error. Deployed 2026-12-22; shared ETA re-checked after deploy.
- **Checked:**
  - 12 test trips against the agencies' own GTFS files (`tools/verify_schedules.py`): 39 legs match to the minute. 2 PVTA legs differ because Transitous offers a holiday-cancelled service (a Transitous bug, not ours; not reported, since that means contacting them). 10 Peter Pan / FlixBus legs have no official GTFS to compare.
  - MBTA live: Transitous and MBTA's own prediction for the same Red Line trip at Park Street agree (21:35 vs 21:35:46).
  - CTA Train, CTA Bus, Pace, Amtraker and CTA alerts answer from the deployed Worker or directly.
  - Dead feed, bad data, no internet, canceled trip, after midnight and Eastern/Central: NavCore tests and Worker tests.
- **Keys:** MBTA, CTA Train and CTA Bus are Worker secrets. `scripts/scan_secrets.py` runs before every push (`scripts/install_hooks.sh`) and refuses the push if a key, or the fingerprint file itself, is missing.
- **Decisions:**
  - Coverage gaps in Transitous (Worcester WRTA, Cape Cod CCRTA, Carbondale) wait for 1.0.10. Champaign MTD's schedule ended 2026-12-19, so it's held back.
  - The Transitland backup (optional) is skipped: Transitous covers both states.
  - "Get off next stop" voice alerts are not in 1.0.9.

### Transit, part 2: agencies Transitous is missing (2026-12-23, app 1.0.10)
- **Agencies (24):** Massachusetts: WRTA (Worcester), SRTA (New Bedford/Fall River), CCRTA (Cape Cod), MeVa, LRTA (Lowell), GATRA, CATA (Cape Ann), MART (Montachusett), FRTA (Franklin), BRTA (Berkshire), NRTA (Nantucket), VTA (Martha's Vineyard). Illinois: Rides MTD, Connect Transit, Decatur, Danville, JAX, Madison County, River Valley Metro (Kankakee), South Central, Galesburg, Quincy, DeKalb. Indiana: Evansville METS. Official feed URLs from transitland-atlas, in `config/regional_transit.json`.
- **Weekly build** (`.github/workflows/regional-transit.yml`, Mondays, or run it by hand): `tools/build_regional_transit.py` downloads and checks each feed (required files, time zone, stops inside the state, end date), fills untimed stops by distance along the route, and writes an index plus one file per stop to the `transit-data` branch (raw.githubusercontent.com, gzip: the largest stop file is 31 KB on the wire). A failed download keeps last week's files; a schedule ending within 14 days shows as a warning on the run; an ended one is marked expired and the app skips it. First build 2026-12-23: 24 of 24 ok, earliest end 2027-01-22 (LRTA, GATRA).
- **In the app:** direct trips (one ride, walking at each end, stops within 800 m) appear with the Transitous options; Nearby lists regional departures within 500 m. The map draws a dashed straight line between stops (these feeds' route shapes aren't kept). One-transfer trips are not offered yet.
- **Live times without keys,** matched by trip id and service day (`LiveOverlay.apply(feed:agencyTag:)`):
  - Live: LRTA, WRTA (3 of 3 matched), Madison County (24 of 24), Danville, Connect Transit (7 of 7 with ids).
  - Scheduled: MeVa (matched 2 of 30). GATRA, MART and FRTA are marked "test" and show as Scheduled: their feeds were empty at 11 PM. **To do: check them on a weekday daytime** with the same script, then set `live_status` to `live` in the config and run the workflow. No app update needed.
- **Checked:** one real trip per agency against the agency's own GTFS zip: all 24 match (River Valley's trip passes the destination twice; the app picks the earlier pass. Evansville's trips are all loops with only the first and last stop timed, so all 21 Wednesday trips were checked to the stop halfway round, timed by distance: 21 of 21 exact). Mount Carmel: the Aces route leaves Roads Church Shelter hourly 7:00-16:00 on weekdays, none on weekends or Christmas Eve/Day. NavCore `RegionalTests`: calendars and removed dates, loops, arrive-by, 25:10 trips, clock-change days, live matching, bad files. A failed or non-zip download keeps the previous files.
- **Licenses:** Massachusetts feeds are under MassDOT's developer license (acknowledge MassDOT; shown). The Illinois and Indiana feeds state no license; they're public GTFS published for trip planners and are credited by name.
- **Still held back:** Harvard shuttles, Champaign-Urbana MTD (ended 2026-12-19), Rockford (ended 2026-10-10), Quad Cities (download blocked).



Steps 1-6 are done. 1.0.7 is the redesign; 1.0.8 is release 2 (tolls, modes, walking) with the MapKit step fix; 1.0.9 adds transit; 1.0.10 adds 24 regional agencies. **Next: Aiden tests transit, weekday live check for GATRA/MART/FRTA, then step 7 (HUMAN GATE: test drive).**

1. **Repo.** `git init`; run `git status` and check that nothing under `voice/` except `AUDIO_SPEC.md` is staged. Then commit.
   **HUMAN GATE:** ask before `gh repo create freeman-nav --public --source . --push`.
2. **Tests workflow.** `gh run watch` for `Tests`. All four jobs should pass. If `swift-actions/setup-swift` fails, switch that job to the preinstalled Swift on the Ubuntu runner, or drop the Linux job and keep the macOS one.
3. **First iOS build.** `build-ios.yml` runs on push. It is expected to fail at first: the app code has never been type-checked.
   - Read the errors with `gh run view --log-failed` (or the `build-log` artifact) and fix them.
   - Repeat until the build succeeds. Don't change NavCore behavior to make the app compile. Change the app layer instead.
   - Likely trouble spots: `@Observable` on the `NSObject` subclasses (`LocationService`, `SearchService`), MapKit-for-SwiftUI content builders in `ContentView.map`, and `Task.detached` captures in `NavigationSession`.
4. **Road database.** `gh workflow run build-roads.yml`. Check that the `roads-latest` release has `roads.sqlite` and read `data/coverage.md`. If the database is very large (more than about 300 MB), shrink the region radii in `config/regions.yaml`.
5. **HUMAN GATE (SideStore):**
   1. Install SideStore by following its official guide.
   2. Add the source `https://raw.githubusercontent.com/<owner>/freeman-nav/main/sidestore/source.json`.
   3. Install Freeman Nav, allow location, and confirm the map and search work and the road data downloads (Settings → Speed limits & lane data).
6. **Shared ETA.**
   1. **HUMAN GATE:** Aiden runs `npx wrangler login` in `share-eta/`, then approves `npx wrangler deploy`.
   2. Set the repo variable: `gh variable set ETA_SERVER_URL --body https://freeman-eta.<subdomain>.workers.dev`.
   3. Rebuild the app (`gh workflow run build-ios.yml`). The Share button appears only when this variable is set.
7. **HUMAN GATE (test drive):** a passenger watches, or the drive is on a familiar route.
   - Collect the debug log from Settings → Export debug log.
   - Every `[SIDE-DISAGREEMENT]` or `[ANGLE-FALLBACK]` line, and every wrong announcement, becomes a NavCore test fixture first and gets fixed second.
8. **Remaining plan work:**
   - Phase 6: the voice pack (needs audio per `voice/AUDIO_SPEC.md`). Add `VoicePackNarrator` behind the existing `Narrator` protocol in `ios/App/Voice/Narrator.swift`.
   - Phase 7: Live Activity, App Intents, glass styling.
   - Phase 8: final check.

## Design notes for whoever continues

- **Routing source:** MapKit (traffic-aware). OSM is used only for lanes and speed limits, by map-matching Apple's route to OSM roads (`MapMatcher`).
- **Instruction parsing:** MapKit gives English sentences, not maneuver types. `InstructionParser` reads them and checks left/right against the route geometry. When the text and geometry disagree on a turn of 35° or more, geometry wins and the step is flagged in the debug log.
- **Announcement timing** is time-based (`GuidanceConfig`): the final prompt plays when time-to-turn ≤ clip duration + lead time (6 s in town, 12 s on highways). Early tiers: 2 mi, 1 mi and ¼ mi on highways; ¼ mi in town if the turn is more than 30 s away. Turns within 300 m are chained ("…then turn left").
- **Voice:** `DefaultDurationEstimator` stands in for real clip lengths until the voice pack exists.
- **Lanes:** shown only when OSM has `turn:lanes` and the data allows the maneuver. Never guessed.
- **Speed limits:** posted values from OSM; otherwise a gray "~" estimate by road class.
- **Road DB contract:** the docstring in `data/build_roads.py`. The app's SQL query in `SQLiteRoadSource.swift` is the same one tested in `data/test_build_roads.py`.
- **Shared ETA:**
  - Only the latest point is stored, and the token is hashed.
  - Data is deleted 60 min after arrival, after 30 min without updates, or 12 h after the trip starts.
  - The app keeps the write token in memory only.

### Metra live times on (2026-12-23)
- Metra key saved as the Worker secret METRA_API_KEY only; the pre-push scan now requires all 4 key fingerprints (MBTA, CTA Train, CTA Bus, Metra).
- /transit/v1/status shows Metra live; the Worker's feed had 35 trains, all 35 trip ids found in Metra's published schedule.
- Train UP-W 42 (Wheaton to Ogilvie, 2026-12-23 morning): Worker predicted Oak Park 10:32:43 and Ogilvie 10:51:37; Transitous's own live data for the same trip id said 10:32 and 10:51; schedule 10:30 and 10:53.
- Not done: comparing with metra.com's Train Tracker. Metra's website refuses automated readers (403) and the Chrome extension wasn't connected.

## 1.0.11 Stories (Beta): plan (2026-12-23)
Rule above all: Stories read from guidance and never write to it. Directions are decided exactly as before; Stories only decide whether it's safe to talk. Proved in phase 7 by running every simulated drive with Stories on and off and comparing direction times.
1. **Timing engine (NavCore `Stories/`, tests first).** `GuidanceEngine.nextAnnouncementETA()` is a read-only prediction of when the next direction will fire. `StoryDirector` decides start / keep going / fade / resume / drop: start only if the story ends 20 s before the next direction at current speed; quiet near maneuvers (longer for exits, merges, roundabouts and chained turns), off-route, rerouting, first and last minute; gaps of 3 min (Some) and 1 min (More); short version under 50 km/h or in dense turns.
2. **Trip shape and memory.** Opening line, linked stories (only with a written, sourced link), crossings, arrival line. History on the phone: no repeats until everything nearby is heard; frequent roads get a per-trip ration of new stories; Clear History button.
3. **Story data.** `stories/` holds the sourced story files (text under CC BY-SA 4.0, separate from the MIT code). `tools/stories/build.py` checks every story (fields, banned direction words, claim quotes found in the cached source text) and writes small region files to the `story-data` branch, like the transit data. The phone downloads regions by bounding box, keeps them offline, and matches stories on the phone; the route never leaves the phone.
4. **About 150 stories** across the 8 areas, written for the ear, each claim tied to a quote from its source; a separate check pass cuts what isn't supported.
5. **Voice slot.** One `StoryVoice` path: a voice-pack clip by line ID if the pack has every line of that story version, else Apple's voice; real clip length or a measured estimate; script export of all story lines with IDs (text only).
6. **App.** Off/Some/More (Off by default, Beta), categories, Skip, Tell me more (parked), Quiet for this trip, soft tone before each story, small card, calls and music handled, Trip Journal with heart / never again, train mode, My Stories (on the phone only, export).
7. **Proof.** 20+ simulated drives on real road geometry (both directions, day and night) with reports: overlaps (target 0), direction timing identical on/off, stories per drive, longest silence. Screenshots, all tests, then release 1.0.11 and a review page.
- **Phase 1 done (timing engine).** `NavCore/Stories/`: `StoryDirector` (pure value), `GuidanceEngine.storyWindow()` (read-only prediction of the next direction), `StorySimulation` (guidance + Stories on a simulated audio timeline that reports every overlap), `Sun` (daylight). Rules: start only if it ends 20 s before the next direction (+10 s before complex maneuvers); while playing, fade if it would end within 8 s of one; a direction always stops a story at once; resume at the interrupted sentence within 90 s if it fits, else drop (more than half told counts as heard). Quiet: first/last minute, 10 s after a maneuver (20 s after complex ones), 150 s before an exit/merge/keep/roundabout/chained maneuver, 15 s after a reroute, while off route. Gaps 3 min (Some) / 1 min (More). Short version below 50 km/h or with a maneuver within 90 s. Tests: 16 Stories tests including "the prediction is never late" and "directions identical with Stories on and off"; all 142 NavCore tests pass locally.
- **Phase 2 done (trip shape, memory) in the engine:** opening line by where the drive starts, arrival line by destination after the last direction, crossings as their own short kind, linking sentences only within 15 min after the linked story, no repeats until every story within 25 km has been heard, roads driven 3+ times in 60 days get about a quarter of their unheard stories per trip, "never again" never plays. History is a `StoryMemory` value the app keeps on the phone (Clear button in phase 6).
- **Phases 3 and 4 done (story data, 143 stories).** Sources checked: Wikipedia (CC BY-SA 4.0, attribution), Wikidata (CC0), NPS / USGS / Library of Congress / Chronicling America (public domain), state and county pages (facts only). `tools/stories/build.py` reads `stories/src/<area>.txt`, refuses direction words (left, right, turn, exit, merge, ahead and their forms) in road stories, and holds back any story with a number or name that isn't in its cached sources; a second manual pass checked the remaining non-name claims, and 40+ unsupported phrases were cut or replaced (for example the Hancock Tower's replaced panes and the Mesker Zoo's Monkey Ship, which turned out to be a one-third scale Santa Maria). Built files are in `stories/dist` (148 KB for all 8 areas), published to the `story-data` branch by `story-data.yml`; the text is CC BY-SA 4.0 (`stories/LICENSE.md`), separate from the MIT code. Counts against targets: Boston 34/35, Cambridge 24/25, Cambridge to Wellesley 18/20, Wabash County 17/20, Gibson County 14/12, Evansville 19/20, linking roads 6/8, Amtrak Effingham to Chicago 11/10 = 143 stories, plus opening and arrival lines. Short areas are short because the sources ran out, not padded. All stories are marked unreviewed until Aiden answers the review page. `StoryDataTests` decodes every published file and fails on direction words, missing sources, broken links or a script mismatch.
- **Phase 5 done (voice slot).** NavCore `StoryVoice.swift`: every line has an ID (`story.<id>.<long|short>.<n>`, links `story.<id>.link.<from>`); a story plays in the voice pack only if the pack has every line of that version, otherwise the whole story is Apple's voice (a missing link clip skips the link rather than mixing voices); `PackStoryDurations` uses real clip lengths, `SpeechRateMeter` learns Apple's speaking rate on the phone for the estimate. `stories/dist/story-lines.txt` is the recording script (1,040 lines with IDs), identical to the app's export; `scripts/build_voicepack.py` now reads it, so story WAVs go in the same pack, which stays off GitHub as before. Tests: 6 new voice tests; all 150 NavCore tests pass locally.
- **Phase 6 done (app).** `ios/App/Stories/`: Settings → Stories (Beta), Off by default, Off/Some/More, topics, train rides, Trip Journal, My Stories, export of story lines, clear history. While driving, a small glass card shows the title and source with large Skip and Quiet buttons; nothing to read or type. A soft two-note tone (generated in memory) plays before every story. Audio session ducks music and stops for calls and Siri; it runs with the screen locked and over Bluetooth like directions. Directions always win: the session tells Stories just before each direction, which stops the story first. After arrival, the Trip Journal lists what played with sources, a heart and "never again". Train mode uses the same engine on the train's path with no turn rules. My Stories can only be added while parked, stay on the phone, and export and restore as a file; they refuse direction words like any road story. Region files download once per area (before the trip starts) and work offline; the route never leaves the phone.
- **Phase 7 done (proof).** `StoryDriveTests`: 28 simulated drives on real road geometry (OpenStreetMap via OSRM, fetched once by `tools/stories/fetch_drives.py`), using the published stories: Cambridge to Wellesley by the Pike and by Comm Ave, around Boston, Mount Carmel to Princeton, Mount Carmel to Evansville, all in both directions, day and night; plus highway, 30% fast, Evansville city, a traffic jam, a missed turn with reroute, lost GPS, no internet, and Some. Every drive ran with Stories off and on: direction times and words identical in all 28, 0 overlaps, 0 stories cut off by a direction. Report: `stories/drive-report.md`. Out of place after fixes: Boston Harbor Islands and Wabash County seat started 10 to 15 km from their point (radius tightened and moved), one story heard on a reroute well off its spot in the old test's reroute (fixed by a realistic reroute). Cost: 0.19 ms of work per location fix with all 155 lines loaded; all areas together are 144 KB, downloaded only where the trip goes. All 152 NavCore tests pass locally.
- **Release (2026-12-23).** Short screenshot check of the changed screens (story card, Stories settings, Journal, My Stories, Settings, driving; light, dark, large text) found two more problems, both fixed: the large-text story card cut its title to one line, and the fix for that took a line from the turn banner. The turn banner now always keeps its full height first. Tests (Linux, macOS, all NavCore tests also on this Mac), iPhone Release build and the short screenshots passed; merged to main. Story data published to `story-data`. The full 51-screen run is left for after release.

## 1.0.12 Trip cost: plan (2026-12-23)
Rule above all: a missing price says so. Never a guess, never $0 for an unknown toll. Trip cost reads the route and never changes directions, transit or Stories.
1. **Toll data.** `tolls/src/<agency>.json`, written by hand from official agency rate pages only, each point with OSM-checked coordinates, road, charged bearing, 2-axle car price per payment type, start/end dates, source link and date checked. `tools/tolls/build.py` validates (no impossible prices, every agency present, dates in order) and writes one small `tolls/dist/tolls.json`, bundled in the app and published to a `toll-data` branch. Illinois Tollway keeps both the 2026 and 2027 rates, chosen by when each point is passed.
2. **Matching (NavCore `Tolls/`, tests first).** A toll counts only if the route passes within a few meters of the point, heading within the charged bearing, on the toll road itself (not crossing over or beside it). Gantries at one place count once. Entry/exit tolls (where an agency charges by section) are priced from the pair of points used. Compare with MapKit's hasTolls: "Has tolls, price unknown", "At least $X", or "about" when we match tolls MapKit didn't report. Reroutes recount what's left.
3. **Payment.** E-ZPass MA, I-PASS, other E-ZPass, none (pay by plate, invoice fee noted). Ask once on the first toll route; until then show the range.
4. **Gas.** MPG (one or city/highway), gas price with the date set, EV miles per kWh and price per kWh. Reminder in the app after 30 days. Without them: tolls only, plus an "Add gas" button.
5. **App.** Route card total with tolls and gas separate; tap for each toll. Route comparison in plain words consistent with Avoid Tolls. Round trip priced separately. Arrival screen cost and a private cost history with Clear. Nothing new while driving except after a reroute that changes tolls. Nothing for walking or transit.
6. **Keeping current.** The phone checks for a new file at most weekly (no route or location sent); rejects damaged files, impossible prices or a missing agency; "Prices may have changed" after 6 months unchecked. A weekly Action watches each official rate page and opens an issue on change; it never publishes prices.
7. **Proof.** 30+ trips against the agencies' own calculators or rate tables (expected, ours, source), Illinois on 2026-12-31 / 2027-01-01 / across midnight, crossing the Pike without using it, unknown price, no internet, bad file, reroute on/off a toll road, a loop. All existing tests; screenshots of new and changed screens only.
- **Phase 1 done (toll data).** `tools/tolls/`: `osm_points.py` (OpenStreetMap toll nodes with the direction of their road, cached), `ma_calculator.py` (MassDOT's own toll calculator, 2 s between requests), `make_sources.py` (official prices + locations → `tolls/src/<agency>.json`, with source links and date checked), `build.py` (validates and writes `tolls/dist/tolls.json`: 10 agencies, 621 points, 179 KB). Verified from official sources: Mass Pike and Ted Williams Tunnel (MassDOT calculator; gantry sums match the calculator's whole trips to the cent, e.g. West Stockbridge to Logan $7.45 / $9.35 / $13.55), Illinois Tollway 2026 and 2027 (the Tollway's rate page data), Chicago Skyway 2026 and 2027, MTA crossings, Port Authority crossings, Maine Turnpike trips entering at York. Located but price unknown: Tobin Bridge, Sumner and Callahan Tunnels (MassDOT publishes no current table), NY Thruway (no official non-NY E-ZPass / Tolls by Mail document readable), New Hampshire and Indiana Toll Road (their rate pages refuse automated readers), Wabash Cannonball Bridge at St. Francisville (private, no price list; the only toll crossing within 60 miles of Mount Carmel; the Harmony Way Bridge is closed). Manhattan's congestion zone is marked "not included". State-dependent discounts are stored per payment type: MTA and Port Authority discounts are for NY/NJ tags only, Maine's for Maine Turnpike accounts only, so E-ZPass MA pays the higher price there.
- **Phases 2–4 done in NavCore (matching, payment, gas).** `NavCore/Tolls/`: `TollData` (decode + validate: damaged file, impossible price, broken reference, or an agency that was in the last good file has gone → rejected; prices older than 6 months flagged), `TollMatcher` (a toll counts when the route passes within 25 m in the charged direction; crossing over/under meets it at an angle and frontage roads run 25 m+ away, so neither counts; gantries and lanes of one toll within 2 km count once; a loop past the same toll counts twice), `TollEstimator` (prices each toll by the local date it's passed in the agency's own time zone; entry/exit pricing for the Maine Turnpike; compares with MapKit's hasTolls: no match + Apple says tolls = "Has tolls, price unknown", some unknown = "At least $X", match + Apple says none = "About $X" and logged; unknown-price points never count without Apple's flag; congestion zone listed as not included), `TripCost` (gas by one MPG or city/highway split by average speed, electric by miles/kWh; 30-day price reminder; headline "About $18.00: $3.40 tolls + $14.60 gas"; "Saves $4.10, 12 min longer"; round trip priced per direction). Payment: E-ZPass MA, I-PASS, other E-ZPass, none; before a choice the card shows the lowest-to-highest range. Tests: `TollTests` (24), all pass locally.
- **Phase 5 (app).** Route card: each driving route shows its cost line ("About $18.00: $3.40 tolls + $14.60 gas", or "Tolls $0.25–$0.60" before a payment is chosen) and, for routes other than the fastest, "Saves $X, N min slower" (tolls and gas together; "slower" to match the Avoid Tolls lines). Tap the line for each toll, its price, agency, sources and date checked; pay-by-plate notes the invoice fees. "Add gas" until the car is set up, a one-time "How do you pay tolls?" on the first toll route, a Round trip button (the way back is routed and priced on its own), "Prices may have changed" after 6 months, and a 30-day gas-price reminder (in the app only). While driving nothing new shows unless a reroute changes the tolls (trip bar, never spoken); tolls already passed are kept and the new route is priced. The arrival card shows the estimated cost and saves it to a private history (Settings → Trip cost, with Clear). Walking, transit and rides show no toll prices. The toll file is built into the app.
- **Phase 6 (keeping prices current).** `toll-data.yml` publishes `tolls/dist/tolls.json` to the `toll-data` branch (refuses impossible prices or a dropped agency). The phone checks it at most once a week and keeps its last good copy. `toll-watch.yml` (Mondays) fingerprints the prices on each official rate source (`tools/tolls/watch.py`, state in `tolls/watch.json`) and opens an issue with the link when one changes; it never changes prices. Weak spots: the Port Authority, Illinois rate page and MassDOT zone page load prices with JavaScript, so they show 0 prices (Illinois is still watched through its 2027 PDF, MassDOT through the calculator); NH and Indiana refuse automated reads.
- **Phase 7 (proof).** `TollTripTests`: 33 real trips (OpenStreetMap road geometry from `tools/tolls/fetch_trips.py`) against each agency's calculator or rate table, every payment type: all match. The checks found and fixed: Illinois ramp booths 15–25 m from the mainline were charged to through traffic (ramp booths now need the route within 10 m); OSM maps Belvidere and Marengo on one carriageway only (the other direction added on OSM's own way); Maine exit 44 gantries were missed (they're on I-295, 1.1 km from the junction); Maine pairs now price in either direction; sums drifted below the cent (now rounded); unknown-price tolls with an unconfirmed direction (Thruway New Rochelle) now count either way, so Boston→NYC says "At least".
- **Released as 1.0.12 (2026-12-24).** Last fixes from the screenshots: a toll-free trip reads "About $0.21 gas, no tolls"; source links name their page; at accessibility text sizes "Fastest" and "Tolls" sit under the route time instead of breaking mid-word (the card scrolls to the cost line and Go). Gates: Linux tests, every NavCore test on Aiden's Mac, and the iPhone build.

### How releases work now (2026-12-24)
- A release needs three things: the Linux tests, every NavCore test on Aiden's Mac, and a successful iPhone build. Every direction, safety and toll test stays.
- Screenshots never hold a release. After publishing, run `screenshots.yml` by hand for the new or changed screens only; fix anything ugly in the next release. It no longer runs on push. One build job feeds light, dark and large-text jobs side by side; each picture is taken when the app's demo mode writes `Documents/demo-ready` (routes loaded, map camera still, tiles drawn), at most 28 s, 3 s for screens with no map.
- The GitHub macOS NavCore job runs only when Tests is started by hand (it repeats the Linux tests). A cancelled or stuck Mac job is retried once, then not waited on.
- XcodeGen comes from its release zip in every workflow (`brew install xcodegen` took 7 of the 27 minutes of a screenshot run).

## 1.0.13 Gas: plan (2026-12-24)
Rule above all: never cost money. Only Text Search and Nearby Search, counted together in the Worker (30 a day, 900 a month); at the limit, Apple stations without prices. Prices are never stored: the phone keeps them in memory for the current trip only.
1. **NavCore (tests first).** `Gas/FuelLevel` (tank size, "Filled up", "Set level", minus the miles driven with the app, "about" always, asks to confirm after 2 weeks or 300 miles) and `Gas/GasAdvisor` (fuel bands; when to search, at most 3 a trip; one ping a trip plus one under 30 miles; great deal = 25¢ under the median of the stations found and $4 net after detour gas and tolls; prices over 48 h never make a deal; detours over 10 min skipped unless under 30 miles; "Cheapest of N stations found"; never near a turn or over a direction or story). Tests: `GasTests`.
2. **Worker `/gas/v1/`.** App-only (a token built into the app by CI from a GitHub secret, compared in constant time), per-caller rate limit, the shared daily and monthly count in a Durable Object, the minimum field mask, Google's error text never passed through. A key check confirms the key is refused by other Google APIs before any search; if it isn't restricted, stop and tell Aiden.
3. **App.** Gas button (route or nearby; best, cheapest, closest; price, its age, detour time, net savings), grade picker, members-only stations off by default, one tap adds the stop (found again through Apple Maps), fuel settings next to Trip cost, in-app pings only. "Prices from Google" credit; stations listed, not drawn on the map. EIA area average is off until an `EIA_API_KEY` secret exists.
4. **Proof.** Simulated fuel levels, deals at and under the limit, no prices, stale prices, no internet, the daily limit, a long empty stretch. Real searches in Cambridge, Wellesley, Mount Carmel, Princeton IN and Evansville, under 30 in total. All existing tests; direction timing unchanged.
- **Phase 1 done (NavCore).** `FuelLevel`, `GasAdvisor`, 19 `GasTests`, all pass on this Mac.
- **Phase 2 done (Worker).** `share-eta/src/gas.ts`, deployed. Only my app: a 32-character token (Worker secret `GAS_APP_TOKEN`, GitHub secret of the same name, built into the app by CI), 6 searches a minute per caller, one shared count of 30 a day (Pacific day, like Google's) and 900 a month in the `GasQuota` Durable Object. Only Text Search (along the route) and Nearby Search; field mask `places.id,displayName,location,fuelOptions,currentOpeningHours.openNow,formattedAddress` (+ `routingSummaries` on route searches); Google's error text is never passed on; prices are neither cached nor stored. Key check: the Google key is refused by the Geocoding API, so it is restricted. No `EIA_API_KEY` secret, so area averages are off (adding the secret turns on `/gas/v1/usage`'s `average: true`; the app part is still to be written). 10 Worker tests (`test/gas.test.ts`): strangers refused, field mask, radius cap, 30 a day across both kinds, 900 a month, no error text, bad requests cost nothing, no key = no call.
- **Phase 3 done (app).** Gas button in the search sheet, on the route card and in the trip bar; list sorted best / cheapest / closest with price, its age, detour (estimate) and savings; regular / midgrade / premium / diesel; members-only stations hidden unless turned on (Settings → Trip cost → Fuel). One tap on "Add stop" drives to the station (found again through Apple Maps); the arrival card then offers "Continue to …". A shared ETA keeps running through the stop. Fuel: tank size, Filled up, Set level, the estimate goes down with miles driven, confirm after 2 weeks or 300 miles. Pings show only in a quiet moment (the Stories window: no direction due, not speaking, no story playing), never as phone notifications, and disappear after 30 s on screen or "Not now". At the limit or offline: Apple's stations without prices. Searches: before leaving only over half a tank (previewing never spends a search otherwise); the Gas button reuses a result for 10 minutes; at most 3 a trip in all.
- **Phase 4 (proof).** `GasTests` (19) cover every fuel band, a great deal, a deal just under the limit (24¢, and 25¢+ but $3.93 net), no prices, prices over 48 h, one ping a trip plus one under 30 miles, Not now, 3 searches at most, a long empty stretch, members-only, net savings, quiet windows. Worker tests cover the daily and monthly limits. All 199 NavCore tests pass on this Mac; guidance code is unchanged (the session only reads its window), so direction timing is the same. Real searches on 2026-12-24, 6 of 30: nearby (8 km) Cambridge 10 of 20 stations priced, Wellesley 11/20, Mount Carmel 5/10, Princeton IN 8/13, Evansville 12/20; along Cambridge→Wellesley 15 of 20 priced, all with a drive time.
- **What doesn't work yet.** Detour times are estimates (straight distance × 1.4 at 25 mph), not routed. A long empty stretch is only known after a route search, so with over half a tank and a long trip that ends above 40 miles, no early check happens. Members-only stations are recognized by name (Costco, Sam's Club, BJ's). "Area average" needs an EIA key. Not checked on a phone or in screenshots yet.
