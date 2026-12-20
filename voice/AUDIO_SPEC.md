# Freeman Nav: Audio Spec

What audio the voice pack needs, how much, and in what format. This assumes the audio comes from the rights holder (the narrator or his representatives) as a recorded session or a file delivery. It is not pulled from films or online video.

---

## 1. Two ways to get the voice (start with Route A)

| | Route A: record the lines directly | Route B: train a voice model |
|---|---|---|
| What's delivered | The exact lines the app speaks | General speech to train a model on |
| Session length | About 3–4 hours of studio time (about 2 hours of finished audio) | About 1–2 hours of dry speech |
| Result | The real voice, every clip exact, no wrong left/right | A model; every clip needs automatic checking and a listening pass |
| Unlisted street names | Skipped or read by the iPhone voice | The model can say anything |

**Recommended:** ask for Route A sections A–D, plus section E as training material. The real recordings cover everything common. The model trained on section E (plus B and C) only fills in rare street names.

---

## 2. Recording script (what to read)

Claude Code generates the final script files: section A from `voice/phrases.yaml` (Phase 6) and section D from the OSM road database (Phase 2). Each line has an ID, and each recorded file is named with its ID.

| Section | Content | Lines | Finished audio |
|---|---|---|---|
| **A. Direction phrases** | Distances ("In a quarter mile"), maneuvers ("turn left", "keep right", "take the exit"), connectors ("onto", "then"), numbers 1–200, letters A–F, North/South/East/West, system lines ("Rerouting", "You have arrived", "Your destination is on the right") | ~400 | ~20 min |
| **B. Phonetic coverage** | 200 Harvard Sentences (the public-domain IEEE 1969 list). They cover every English sound, which teaches the model pronunciation. | 200 | ~10 min |
| **C. Driving sentences** | Full natural directions: "In half a mile, turn left onto Massachusetts Avenue, then keep right." | ~150 | ~10 min |
| **D. Local street names** | Street names and highway refs within the home regions (Cambridge/Boston and Mount Carmel areas), each read on its own and in a carrier sentence: "Turn right onto ___." | 1,500–3,000 | ~45–75 min |
| **E. Free narration** | Calm, steady reading of a public-domain text (any classic essay or travel writing) | — | ~30 min |

**Total:** about 2 hours of finished audio, so plan a 3–4 hour session including retakes.

**Delivery style:**
- The calm narrator register throughout. Not acting, not whispering.
- Even pace, a normal speaking speed. The pipeline speeds clips up about 12% afterward, so don't rush.
- Read each line on its own with a short silence before and after, and no breaths cut into the start.
- Two takes of every line in section A. Left and right lines must be clearly separated.

---

## 3. If training only (Route B amounts)

How much usable speech is needed after cleaning:

| Usable speech | Result |
|---|---|
| 10–30 sec | Zero-shot cloning only. Recognizable, but it drifts and gets numbers wrong. Not enough. |
| **30 min** | The minimum for a solid fine-tune |
| **1–2 hours** | The target. Consistent voice, good pronunciation. |
| 3+ hours | Little gain unless it adds new speaking styles |

**Raw-to-usable ratio:**
- Dry studio recordings: about 90% survives cleaning.
- Mixed material (music beds, other voices, effects): often only 30–50% survives.

Ask for dry audio.

---

## 4. Technical specs (ask for exactly this)

- **Format:** WAV or FLAC, 48 kHz (44.1 is fine), 24-bit, **mono**
- **Dry:** no music, no reverb, no added effects, no heavy compression or limiting, no noise reduction already applied (the pipeline does its own)
- **Levels:** peaks around −6 dBFS; never clipped
- **Room:** quiet and treated; noise floor below −60 dBFS
- **Consistency:** the same mic, distance and room for the whole session. If split across days, record 10 lines from section A again on each day.
- **One speaker only:** no director cues or crosstalk left in the files
- **Files:** one file per line, named by line ID (`A_0123.wav`), plus `transcript.csv` with columns `id,text,take`. Because this is read from a script, the text is exact, so the pipeline skips Whisper transcription for these files.
- **Section E:** can be one long file plus the text that was read

**Delivery:** a private shared folder, downloaded straight into `voice/raw/`. Never put it in the GitHub repo.

---

## 5. Where to start

1. **Now (no audio needed):** run Phase 2 of BUILD_PLAN.md so Claude Code can produce the street-name list for section D, and Phase 3 so `phrases.yaml` for section A comes out of NavCore's token list.
2. **Then:** Claude Code exports `voice/script/recording_script.pdf` plus a matching `.csv`: sections A–D with IDs, the Harvard Sentences, and suggested section E text.
3. **Send the script and Section 4's specs** to whoever is recording, as the request.
4. **When files arrive:** put them in `voice/raw/`. Claude Code checks them against `transcript.csv` (missing IDs, clipping, sample rate) before Phase 6 starts.

### Pipeline changes when Route A audio arrives
- Phase 6 step 1: skip music removal and the speaker filter for scripted files. Still run splitting, loudness normalization and the clipping check.
- Phase 6 step 5: for every phrase or street with a recording, use the **best recorded take** instead of a model render. The model renders only the street names that weren't recorded.
- The QA page (Phase 6 step 7) still plays every direction phrase for approval before packaging.
