# PROGRESS: Freeman Nav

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
- **Tested:** 9 Worker tests; a scripted trip on the live server (updates, wrong token, viewer page, arrival). The 30-minute idle expiry check on the live server was still running when this was written.
- **Left:** Aiden updates to 1.0.2 and tries Share ETA from the phone.

## Next steps for Claude Code (in order)

Steps 1-5 are done. Step 6 is deployed and 1.0.2 is released. **Next: step 7 (HUMAN GATE: test drive).**

Road-data expansion (dry run only, nothing published): `measure-road-sizes.yml` measures a highways-only base and
per-state packs for 26 areas (IL and every state east and south of it, without AR and LA). Aiden's cap for the first
download is 500 MB. The app and `build-roads.yml` don't change until Aiden has seen the sizes.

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
