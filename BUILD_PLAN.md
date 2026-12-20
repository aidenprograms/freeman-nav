# Freeman Nav: Build Plan for Claude Code

> **Status:** much of Phases 1–5 is already written and tested. Read `PROGRESS.md` first; it says exactly what's done and what to do next.

A personal iPhone navigation app with:

- Apple's own map, search, traffic-aware routing and ETA
- Lane guidance and speed limits from OpenStreetMap
- A live shared-ETA link
- A custom narrator voice pack

Target cost: $0. The only possible spend is about $10 of extra GPU time if the free voice-training quota runs short.

Claude Code works through the phases in order. Each phase ends with an automatic check. Steps marked **HUMAN GATE** stop the build until Aiden finishes them and says to continue.

---

## Phase 0: Aiden's setup (before starting Claude Code)

Everything here is free. Do it on the 2017 MacBook Pro.

1. **Command-line tools.** In Terminal: `xcode-select --install`, then install Homebrew. Then:
   `brew install git gh python@3.11 ffmpeg node osmium-tool`
2. **Claude Code.** Install it using the current instructions on docs.claude.com. Start it from inside the project folder.
3. **GitHub.** Make a free account and run `gh auth login`.
4. **Cloudflare.** Make a free account (no card needed). Later, Claude Code will run `npx wrangler login`, which opens a browser window where you approve it.
5. **Kaggle.**
   - Make a free account and verify your phone number. Kaggle requires this before it allows GPU notebooks.
   - Go to Settings → API → Create New Token. Move the downloaded `kaggle.json` to `~/.kaggle/kaggle.json`, then run `chmod 600 ~/.kaggle/kaggle.json`.
6. **Apple ID for sideloading.** A separate free Apple ID is recommended.
7. **Project folder.** Make the folder `~/freeman-nav`, put `BUILD_PLAN.md` and `CLAUDE.md` in it, and create `~/freeman-nav/voice/raw/`.
8. **Voice audio.** Put 30–120 minutes of clean, calm narration in `voice/raw/`.
   - Any format works: mp3, m4a, wav or flac.
   - Long files are fine.
   - Also make `voice/raw/REFERENCE.txt` naming the single cleanest file, with a timestamp where only the narrator is talking. The speaker filter uses it to recognize the narrator.
   - Nothing in `voice/` is ever committed, uploaded publicly or shared.
9. **Home regions.** Fill in `config/regions.yaml` (Claude Code creates the template) with center points for the areas you drive in. For example, Cambridge MA with a 40 km radius and Mount Carmel IL with a 40 km radius.

Kickoff prompt to paste into Claude Code:

```
Read CLAUDE.md and BUILD_PLAN.md fully. Execute the phases in order. Before each phase, restate its exit check. Stop at every HUMAN GATE and wait for me. Do not skip tests.
```

---

## Repository layout

```
freeman-nav/
  CLAUDE.md
  BUILD_PLAN.md
  config/regions.yaml
  .gitignore                    # must exclude voice/raw, voice/work, voice/out, *.wav, *.flac, *.m4a, *.mp3, voicepack*
  NavCore/                      # Swift package, platform-independent logic, tested on Linux + macOS CI
    Sources/NavCore/
      Geometry/                 # polyline math, snapping, bearings, haversine
      Guidance/                 # step tracker, off-route detector, announcement scheduler
      Instructions/             # MapKit instruction-string parser -> structured Maneuver
      Roads/                    # SQLite road DB reader, map matcher (HMM/Viterbi), lane + speed lookup
      Phrases/                  # maneuver -> phrase-token sequence; street-name normalizer
    Tests/NavCoreTests/         # includes GPX/JSON simulated drives in Fixtures/
  ios/
    project.yml                 # XcodeGen spec (no local Xcode needed)
    App/                        # SwiftUI app
    LiveActivity/               # widget extension (Phase 7)
  data/                         # OSM road DB pipeline (Python)
  voice/                        # voice pipeline scripts + Kaggle notebooks (audio dirs gitignored)
  share-eta/                    # Cloudflare Worker (TypeScript)
  sidestore/source.json         # SideStore app source, served from GitHub Pages
  .github/workflows/
    test.yml                    # NavCore tests (ubuntu + macos)
    build-ios.yml               # unsigned IPA -> GitHub Release -> update sidestore/source.json
    build-roads.yml             # monthly OSM rebuild -> roads.sqlite on the roads-latest release
```

---

## Phase 1: Repo scaffold and CI

1. Run `git init` and create the layout above with a strict `.gitignore`. Check it: `git check-ignore voice/raw/anything.wav` must print the path.
2. **HUMAN GATE:** ask Aiden to approve creating a **public** GitHub repo (`gh repo create freeman-nav --public`). Public repos get free macOS CI minutes. No secrets and no audio ever go into it.
3. `test.yml`: run `swift test` in `NavCore/` on `ubuntu-latest` and `macos-latest`.
4. `build-ios.yml` (macOS runner, latest Xcode on the image):
   - `brew install xcodegen && cd ios && xcodegen generate`
   - Build unsigned:
     ```
     xcodebuild -project FreemanNav.xcodeproj -scheme FreemanNav -sdk iphoneos \
       -configuration Release -derivedDataPath build \
       CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
     mkdir -p Payload && cp -R build/Build/Products/Release-iphoneos/FreemanNav.app Payload/
     zip -qry FreemanNav.ipa Payload
     ```
   - Upload the `.ipa` to a GitHub Release tagged `v<build-number>`.
   - Regenerate `sidestore/source.json` (AltStore/SideStore source format: app name, bundle ID, version list with download URL, date and size) and publish it with GitHub Pages.
5. Placeholder app: one screen with a MapKit map. Deployment target is iOS 17.

**Exit check:** both workflows are green and the release has a downloadable `.ipa`.

**HUMAN GATE:**
1. Install SideStore by following its official guide. Pairing with the Mac is needed once.
2. In SideStore, add the source URL Claude Code prints.
3. Install the placeholder app and confirm it opens.

---

## Phase 2: OpenStreetMap road database and coverage report

1. `data/fetch.py`: download the Geofabrik extracts `north-america/us/massachusetts-latest.osm.pbf` and `north-america/us/illinois-latest.osm.pbf` (cached, never committed).
2. `data/build_roads.py` (pyosmium):
   - **Keep:** drivable `highway=*` ways (motorway…residential, plus `_link` roads, unclassified, service only if named).
   - **Store per way:** OSM id, name, ref, highway class, oneway (normalize `-1`), and these tags:
     - `maxspeed`, `maxspeed:forward`, `maxspeed:backward`
     - `lanes`, `lanes:forward`, `lanes:backward`
     - `turn:lanes`, `turn:lanes:forward`, `turn:lanes:backward`
     - `destination`, `destination:ref`
   - **Speed parsing:** `"35 mph"` → 35 mph. A bare number is km/h per the OSM convention, so convert it. Keep the raw string too.
   - **Segments:** split ways into node-to-node segments. Store start and end node ids (for connectivity), bearing, length and geometry.
   - **Index:** an SQLite R-tree on segment bounding boxes, and an index on node ids.
   - **Output:** `roads.sqlite`, uploaded uncompressed by `build-roads.yml` to the `roads-latest` release (iOS has no built-in zstd, and an uncompressed file avoids a decompression step). The schema version lives in a `meta` table.
3. `data/coverage.py`: for each region in `config/regions.yaml`, report:
   - The % of km by road class that has a speed limit.
   - The % of intersections on primary, secondary, trunk and motorway roads whose approach segment (within 150 m) has lane arrows.
   - Output `data/coverage.md`.
4. Add ODbL attribution ("© OpenStreetMap contributors") to the app's About screen.

**Exit check:**
- The DB opens and passes known lookups. Write at least 5 assertions: a highway segment in each state with a known limit and class, and an R-tree nearest-segment query.
- `coverage.md` is generated.

**HUMAN GATE (optional):** Aiden reads the coverage report. Missing tags on his routes can be added at openstreetmap.org and picked up by the monthly rebuild.

---

## Phase 3: NavCore guidance engine (pure Swift, fully tested)

This is the safety-critical core. Every module needs unit tests, and every simulated drive must pass.

1. **Instruction parser.** MapKit's `MKRoute.Step` gives only a sentence of text, not a structured maneuver type. Parse the English instruction text into structured data:
   - **Maneuver types:** turnLeft, turnRight, slightLeft, slightRight, sharpLeft, sharpRight, uTurn, keepLeft, keepRight, exit(number?, side?), merge, roundabout(exitIndex), continue, arrive(side?), depart.
   - **Other fields:** street name ("onto X" / "toward X"), road ref, and compass direction.
   - **Backup check:** compute the turn angle from the step geometry (incoming bearing vs. outgoing bearing). If the text and the angle disagree on left vs. right, trust the angle and log it.
   - **Unknown strings:** handle them gracefully. Fall back to the turn angle and log the raw text so it can be added to the test set.
2. **Step tracker.**
   - Snap the GPS position to the route polyline, using the course to break ties.
   - Track distance along the route.
   - Move to the next step when the maneuver point is passed by more than 15 m.
   - Compute remaining distance, and ETA from MapKit's expected travel time scaled by the progress made.
3. **Off-route detector.** Trigger when the position is more than 50 m from the route for 3 or more consecutive fixes and the heading differs by more than 60°, or after 10 s of continuous deviation. Ask for a new route at most once every 15 s.
4. **Announcement scheduler.** Schedule by time, not fixed distance:
   - `trigger when timeToManeuver <= clipDuration + leadTime`.
   - Lead times are 6 s in town and 12 s on highways.
   - Early-warning tiers: on highways 2 mi, 1 mi and ¼ mi; on city streets ¼ mi (if more than 30 s away) and 500 ft.
   - If two maneuvers fall within 300 m of each other, chain them: "…then turn left".
   - Never queue an announcement for a maneuver that has already been passed.
5. **Road matcher.**
   - Sample the route every 10 m.
   - Candidate segments are those within 20 m.
   - Run an HMM/Viterbi match: the emission score is a Gaussian on distance (σ = 5 m), and the transition score rewards connected segments and continuous bearing.
   - Output the matched segment sequence and the direction of travel on each way.
6. **Lane advisor.**
   - Find the segment approaching each maneuver. Search back up to 150 m, because turn lanes are often tagged on a short split way.
   - Read `turn:lanes` (or `:forward`/`:backward` by travel direction). Lanes are listed left to right, separated by `|`, with `;` for lanes that allow more than one move.
   - **Lanes that allow each maneuver:**
     - left / sharp left: `left`, `sharp_left`
     - slight left: `slight_left`, `left`
     - through / continue: `through`, `none`, empty
     - right turns: the mirror of the left rules
     - U-turn: `reverse`, `left`
   - If the next maneuver is within 300 m, narrow the choice to lanes that also allow that maneuver.
   - With no data, return `nil` and show no lane UI. Never guess.
7. **Speed limit lookup.**
   - Find the nearest segment within 25 m whose bearing is within 45° and whose oneway direction is valid. While navigating, prefer segments on the matched route.
   - Return `(limitMph, source: .posted | .estimated)`.
   - The estimate comes from a class table that is clearly labeled. The UI shows estimates in gray with "~".
8. **Phrase composer.**
   - Turns a Maneuver plus distance tier into a list of tokens, e.g. `[dist.quarter_mile, man.turn_right, conn.onto, street:<key>]`.
   - **Street-name normalizer:** lowercase; expand abbreviations (St→Street, Ave→Avenue, Rd→Road, Blvd→Boulevard, Pkwy→Parkway, Hwy→Highway, N/S/E/W→North/South/East/West); speak refs as "Interstate 93", "Route 2", "US 45".
   - When a street name or ref has no clip, drop the street token rather than mixing voices. A setting can switch the fallback to the system voice.
9. **Simulated drives** (`Tests/Fixtures/`). Hand-build at least 8 routes with GPS traces covering:
   - a straight drive
   - a missed turn and reroute
   - a highway exit
   - back-to-back turns
   - a roundabout
   - GPS jitter (±15 m noise)
   - a tunnel gap (no fixes for 20 s)
   - arrival on the left or right side

   Each fixture asserts the expected announcements in order, with the right maneuver, left/right side and street.

**Exit check:** `swift test` is green on both CI runners, and no announcement anywhere has the wrong left/right side.

---

## Phase 4: The iOS app (system voice first)

1. **Info.plist:**
   - `NSLocationWhenInUseUsageDescription` and `NSLocationAlwaysAndWhenInUseUsageDescription`
   - `UIBackgroundModes`: `location`, `audio`
2. **Map:** a SwiftUI `Map` with `.mapStyle(.standard(showsTraffic: true))`, the route drawn with `MapPolyline` (alternate routes dimmed), and a camera that follows the user's heading while navigating.
3. **Search:** `MKLocalSearchCompleter` for autocomplete and `MKLocalSearch` for results, in a bottom sheet styled like Apple Maps (glass material, rounded cards, Favorites row, Recents). Favorites are stored locally.
4. **Routes:** `MKDirections` with `transportType = .automobile` and `requestsAlternateRoutes = true`. Show cards with ETA, distance and route name. Add a Look Around preview (`MKLookAroundSceneRequest` + `LookAroundPreview`) on the destination card.
5. **Navigation screen:**
   - Top banner: maneuver arrow, distance, street.
   - Lane strip: arrows with the valid lanes lit, shown only when the data exists.
   - Speed-limit sign in the bottom corner, US style (white rectangle, "SPEED LIMIT"). Gray with "~" when estimated.
   - Optional over-limit chime at the limit + 5 mph, off by default.
   - Bottom card: arrival time, minutes left, miles left, End button, Share ETA button.
6. **Voice output:**
   - Use `AVAudioSession` category `.playback`, mode `.voicePrompt`, options `.duckOthers` and `.interruptSpokenAudioAndMixWithOthers`.
   - Phase 4 uses `AVSpeechSynthesizer`. Phase 6 swaps in the voice pack behind the same `Narrator` protocol.
7. **Road DB:** download `roads.sqlite` from the `roads-latest` release on first launch (on Wi-Fi), check the schema version, and save it to Application Support.
8. **Rerouting:** NavCore asks for a new route → `MKDirections` from the current location → rerun road matching.
9. **Debug overlay** (hidden; long-press the speed sign): matched segment id, lane tag, raw instruction string, off-route state. Log raw MapKit instruction strings to a local file that Aiden can export, to grow the parser's tests.

**Exit check:** the `.ipa` builds in CI, and NavCore tests still pass.

**HUMAN GATE:**
1. Install the build from SideStore.
2. Test **as a passenger**, or on a familiar route with a passenger watching the screen.
3. Report wrong directions, lanes or speed limits by screen recording or a debug-log export.
4. Claude Code turns each failure into a new test fixture before fixing it.

---

## Phase 5: Shared ETA (Cloudflare Worker, free plan)

1. Set up `share-eta/` with Wrangler and TypeScript. It uses a Durable Object class `Trip` with SQLite storage, which the free plan requires.
2. **API:**
   - `POST /api/trip` → creates `{ tripId: 128-bit random, writeToken: 256-bit random }` and returns `viewerUrl = https://<worker>.workers.dev/t/<tripId>`.
   - `POST /api/trip/:id/update` (header `Authorization: Bearer <writeToken>`) with `{lat, lon, heading, speedMph, etaEpoch, remainingMiles, destName}`. Keep only the latest point, with no history trail.
   - `POST /api/trip/:id/end` → state `arrived`. A Durable Object alarm deletes the trip after 60 minutes. Trips with no update for 30 minutes also expire.
   - `GET /api/trip/:id/state` → the latest state as public read-only JSON.
   - `GET /t/:id` → a viewer page:
     - one HTML file, MapLibre GL with OpenFreeMap tiles (no key; check the current style URL)
     - polls every 10 s
     - shows a big countdown ETA, the destination name, and an "Arrived ✓" state
     - includes `<meta name="robots" content="noindex">`
3. **HUMAN GATE:** Aiden runs `npx wrangler login`, then approves `npx wrangler deploy`.
4. **App:**
   - The Share ETA button creates a trip and opens `MFMessageComposeViewController` pre-filled with "Heading to {dest}, ETA {time}. Live: {url}". Aiden taps Send.
   - Updates go out every 20 s while navigating. Arrival calls `/end`.
   - A per-favorite setting ("Auto-share with…") stores a contact and opens the pre-filled text automatically when navigation starts.
   - The write token stays only in memory and the app's Keychain, and never appears in the URL.
5. Add Worker tests (Vitest + Miniflare): bad token → 401, expiry, deletion after arrival.

**Exit check:** Worker tests pass, and a test trip run from a script updates the page live, then expires.

---

## Phase 6: Voice pack (free GPUs on Kaggle)

All audio stays local or in **private** Kaggle datasets and notebooks. Nothing goes in git.

1. **Prepare the audio.** Use Kaggle for the GPU-heavy steps, because the Intel Mac is too slow.
   - Upload `voice/raw/` as a **private** Kaggle dataset: `kaggle datasets create`, with `"isPrivate": true` in `dataset-metadata.json`. Check that it's private afterward.
   - Notebook `voice/nb_prep.ipynb` (GPU on, pushed with `kaggle kernels push`, `"enable_gpu": true`, `"is_private": true`) runs these steps:
     1. **Music removal:** `demucs --two-stems=vocals -n htdemucs`
     2. **Splitting:** Silero voice detection, clips 3–15 s
     3. **Speaker filter:** ECAPA embeddings (SpeechBrain), keeping clips with cosine similarity ≥ 0.75 to the clip named in REFERENCE.txt. Tune the threshold by listening to a sample of 20 rejects and 20 accepts.
     4. **Transcripts:** faster-whisper `large-v3`
     5. **Filtering:** drop clips with low transcript confidence, leftover music (energy check) or clipping. Normalize to −23 LUFS and 32 kHz mono.
   - Output: `dataset.list` in GPT-SoVITS format, plus clips and statistics (total minutes kept and rejection reasons).
2. **Training** (`voice/nb_train.ipynb`): GPT-SoVITS fine-tune, run headless with its command-line training scripts, at a pinned version that Claude Code has confirmed works.
   - Fallback if headless training fails: F5-TTS fine-tune.
   - Keep checkpoints in Kaggle output only.
3. **Phrase bank** (`voice/phrases.yaml`, generated by Claude Code from the NavCore token list):
   - **Distances:** In 2 miles, 1 mile, a half mile, a quarter mile, 1,000 feet, 500 feet, 300 feet, "Now"
   - **Maneuvers:** turn left/right; slight and sharp left/right; make a U-turn; keep left/right; take the exit (left/right); take exit; merge onto; continue on; at the roundabout, take the first…fifth exit
   - **Connectors:** onto, toward, then
   - **Tokens:** numbers 1–200, letters A–F, North/South/East/West
   - **System lines:** "Starting route", "Rerouting", "You have arrived", "Your destination is on the left/right", "GPS signal lost", "Resuming guidance"
   - **Whole sentences:** the 200 most common maneuver-plus-street combinations for Aiden's regions (from OSM names near major intersections), rendered as single clips for natural flow
4. **Street names:** every unique `name` and `ref` within the `regions.yaml` circles, plus statewide motorway and trunk refs, run through the same normalizer as NavCore.
5. **Rendering and quality control** (`voice/nb_render.ipynb`):
   - Render 6 takes per phrase and 3 per street name.
   - Speed every take up ×1.12 with ffmpeg `atempo` (keeps the pitch).
   - **Transcript check:** run faster-whisper on every take. A phrase-bank take passes only if it matches exactly, ignoring case and punctuation. Street names pass with ≤1 word error.
   - Choose among the passing takes by the highest UTMOS score.
   - Phrase-bank items with no passing take fall back to the system voice, and are listed in the report.
6. **Package:** `voicepack.zip` containing `manifest.json` (`{version, phrases: {token: file}, streets: {normalizedKey: file}, durations}`) and AAC `.m4a` files. Download it to `voice/out/`, which is gitignored.
7. **HUMAN GATE (safety):**
   - Claude Code builds `voice/out/qa.html`, a local page that plays every direction phrase (left, right, keep, exit, roundabout) beside its text.
   - Aiden listens to all of them and approves.
   - Any take where left and right are wrong, or where the clip is cut off, is re-rendered.
8. **App:**
   - A "Voice" settings screen with an Import button (document picker for `.zip`), which unpacks the pack into Application Support and checks the manifest.
   - The `VoicePackNarrator` plays token clips back to back using `AVQueuePlayer` with 60 ms gaps. Whole-sentence clips are used when one exists.
   - Aiden AirDrops `voicepack.zip` to his phone, then picks Save to Files and imports it.

**Exit check:**
- Every token NavCore can emit has a clip or a recorded fallback (unit test against the manifest).
- The QA page is approved.
- Imported on the phone, the pack plays a full simulated route.

---

## Phase 7: Lock Screen ETA and polish

1. Live Activity (ActivityKit + widget extension) showing the next maneuver, distance and ETA on the Lock Screen and Dynamic Island, with updates from the app (no push).
   - **Test under SideStore early.** Extensions use extra App IDs under free signing.
   - If it doesn't work, drop the extension and keep everything else.
2. App Intents: "Navigate Home" and "Share my ETA" for Siri and the Shortcuts app.
3. Visual polish to match the Apple Maps feel: glass materials, SF Symbols maneuver arrows, haptic on each announcement, dark mode, Dynamic Type.

**Exit check:** CI is green, and the app installs and runs in SideStore with the extension, or with it cleanly removed.

---

## Phase 8: Final check (Claude Code runs it and reports)

- [ ] `swift test` green on Linux and macOS; Worker tests green
- [ ] All simulated drives: no wrong left/right, no announcement after its maneuver
- [ ] `git log -p | grep -iE '\.(wav|mp3|m4a|flac)|kaggle.json|writeToken'` finds nothing
- [ ] The Kaggle dataset and notebooks show as private
- [ ] `coverage.md` is current; the monthly rebuild workflow is scheduled
- [ ] The SideStore source shows the latest build
- [ ] A shared-ETA test trip works and expires
- [ ] One-page README for Aiden: how to update, re-import the voice, export debug logs, and what to do if SideStore signing breaks

## Known limits

- Free signing lasts 7 days. SideStore refreshes it in the background, but it can break if Apple changes the rules.
- Lane and speed coverage only goes as far as OpenStreetMap's tagging. Road signs win when they disagree with the app.
- MapKit gives no structured maneuver types, so the instruction parser plus the turn-angle backup are the weakest link. The debug log exists to keep improving them.
