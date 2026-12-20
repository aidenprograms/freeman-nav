# Freeman Nav

A personal iPhone navigation app:

- Apple's map, search and traffic-aware routing
- Lane guidance and speed limits from OpenStreetMap
- A live ETA link you can text to someone
- A custom narrator voice (coming in Phase 6)

It runs for free. GitHub's cloud Macs build it, SideStore installs it with a free Apple ID, and Cloudflare's free plan runs the ETA link.

| Folder | What it is |
|---|---|
| `NavCore/` | The navigation brain: turn detection, timing of spoken directions, lanes, speed limits. Fully tested. |
| `ios/` | The iPhone app. |
| `data/` | Builds the speed-limit and lane database from OpenStreetMap. |
| `share-eta/` | The tiny server behind the shared-ETA link. |
| `voice/` | Audio spec and (later) the voice pipeline. Audio files never go in git. |
| `BUILD_PLAN.md`, `CLAUDE.md`, `PROGRESS.md` | Instructions for Claude Code. |

**Everyday use**
- **Update the app:** new builds appear in SideStore automatically after each push.
- **Expiry:** apps signed with a free Apple ID expire after 7 days, and SideStore refreshes them in the background.
- **Bugs:** Settings → Export debug log, then send it to Claude Code with a description of what went wrong.
- **Road data** rebuilds on the 3rd of each month. Re-download it in Settings → Speed limits & lane data.

Map, search and routes: Apple Maps. Speed limits and lane data © OpenStreetMap contributors (ODbL).
