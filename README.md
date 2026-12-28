# CorpseGPS

**Turn-by-turn from the other side.**

A personal iPhone navigation app:

- Apple's map, search and traffic-aware routing
- Lane guidance and speed limits from OpenStreetMap
- Just Ride: no destination, just stories about the places around you
- Stories about the places you pass, on any road, between directions and never over them (on for new installs)
- Transit trips, with live times where an agency provides them
- Toll and gas cost estimates, and gas prices nearby
- A live ETA link you can text to someone
- "The Deceased", an original voice, or an iPhone voice, or a voice pack you record or import

It runs for free. GitHub's cloud Macs build it, SideStore installs it with a free Apple ID, and Cloudflare's free plan runs the server.

**What leaves the phone:** searches and routes go to Apple Maps, transit trips to Transitous and the transit agencies' services, and nearby gas searches to this project's Cloudflare server, which asks Google. Stories ask Wikipedia about squares of the map 3 to 7 miles wide: the ones you're in and the ones coming up. Wikipedia sees those squares and your internet address, never your exact position, and you can turn this off in Settings. While you share an ETA, your location and arrival time go to that server so the link can show them. Road data and prices are downloaded from GitHub. Your recorded voice pack stays on the phone unless you export it.

| Folder | What it is |
|---|---|
| `NavCore/` | The navigation brain: turn detection, timing of spoken directions, lanes, speed limits. Fully tested. |
| `ios/` | The iPhone app. |
| `data/` | Builds the speed-limit and lane database from OpenStreetMap. |
| `share-eta/` | The small Cloudflare server for shared ETAs, live transit times and gas prices. |
| `stories/`, `tolls/`, `gas/` | Story text and price data the app uses. |
| `voice/` | Voice pack specs and the recording list. Audio never goes in git, except the bundled voice in `ios/Resources/TheDeceased`. |
| `BUILD_PLAN.md`, `CLAUDE.md`, `PROGRESS.md` | Instructions for Claude Code. |

**Everyday use**
- **Update the app:** new builds appear in SideStore automatically after each push.
- **Expiry:** apps signed with a free Apple ID expire after 7 days, and SideStore refreshes them in the background.
- **Bugs:** Settings → Export debug log, then send it to Claude Code with a description of what went wrong.
- **Road data** rebuilds on the 3rd of each month. Re-download it in Settings → Speed limits & lane data.

Map, search and routes: Apple Maps. Speed limits and lane data © OpenStreetMap contributors (ODbL).

The Deceased was made with [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) (Apache License 2.0). He isn't a real person. Subway and commuter rail lines: MBTA data provided by MassDOT.
