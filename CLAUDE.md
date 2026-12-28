# CLAUDE.md: CorpseGPS project rules

You are building CorpseGPS by following BUILD_PLAN.md. Read PROGRESS.md first: much of the code already exists. These rules apply to every phase.

## Order and gates
- Do the phases in order. Before each one, restate its exit check. A phase is done only when its exit check passes.
- Stop at every **HUMAN GATE** and wait for Aiden to say continue.
- Ask before: creating or renaming the GitHub repo, `wrangler deploy`, creating any Kaggle dataset or notebook, any step that costs money, and anything that sends a message to another person.

## Privacy and secrets
- Never commit audio (`.wav .mp3 .m4a .flac .ogg`), `voice/raw`, `voice/work`, `voice/out`, `voicepack*`, model checkpoints, `kaggle.json`, Cloudflare tokens or write tokens. Run `git status` and check the ignore rules before every commit.
  - **One exception (Aiden, 2026-12-28):** "The Deceased" (manifest name "Porch Deep"), an original blend of licensed Kokoro voices, is not a real person. Its 244 direction clips live in `ios/Resources/TheDeceased` and ship in the app. His story clips are published only as GitHub release files, never in git.
  - The "598" packs and any cloned voice of a real person never ship. `scripts/check_app_audio.py` checks every built app.
- Kaggle datasets and notebooks with audio are always private. Check after creating them with `kaggle datasets list --mine` / `kaggle kernels list --mine`.
- Never print secret file contents to the terminal.
- Any other voice pack (recorded, imported or cloned) is never uploaded to GitHub, Cloudflare or any public URL.

## Safety-critical code
- NavCore (instruction parser, step tracker, off-route detector, announcement scheduler, lane advisor, speed lookup) changes only with tests. Every bug Aiden reports becomes a failing test fixture before it gets fixed.
- A wrong left/right side in any test is a release blocker.
- With no lane data, show no lane UI. Estimated speed limits are always labeled as estimates.
- No announcement may play for a maneuver that has already been passed.

## Environment notes
- The Mac is a 2017 Intel MacBook Pro that can't run current Xcode. Don't try to build the iOS app locally. All iOS builds go through `build-ios.yml` on GitHub's macOS runners. Use `gh run watch` and `gh run view --log-failed` to follow and debug them.
- The iOS project comes from `ios/project.yml` via XcodeGen. Never hand-edit `.xcodeproj`.
- Heavy audio work runs on Kaggle GPUs, pushed with the `kaggle` CLI. Pull the outputs with `kaggle kernels output`.
- Python: use a venv at `.venv` with Python 3.11.

## Style
- NavCore: Swift 6 language mode (strict concurrency). The app target uses Swift 5 language mode to keep the first CI builds simple; it can move to Swift 6 once it builds cleanly. Deployment target iOS 17.
- Keep NavCore free of UIKit/MapKit imports so it tests on Linux. The app layer converts MapKit types into NavCore types.
- Commit small, with clear messages. One phase can be many commits.
- When a phase finishes, add a short entry to `PROGRESS.md`: what was built, what was tested, what's left.
