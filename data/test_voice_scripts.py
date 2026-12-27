"""Tests for scripts/export_voice_lists.py and scripts/build_voicepack.py. Run: python -m pytest data/"""
import json
import math
import pathlib
import shutil
import struct
import sys
import wave
import zipfile

import pytest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import build_voicepack as bv  # noqa: E402
import export_voice_lists as ep  # noqa: E402


def test_streets_sort_by_class_then_distance_and_merge_spellings():
    best = {"Far Pike": (1, 30.0), "Elm St": (6, 0.1), "Near Pike": (1, 2.0), "Elm Street": (3, 9.0), "??": (1, 0.0)}
    keys = {"Far Pike": "far pike", "Near Pike": "near pike", "Elm St": "elm street", "Elm Street": "elm street"}
    rows = ep.street_rows(best, lambda raws: [[f"street:{keys[r]}", keys[r].title()] if r in keys else [] for r in raws])
    assert rows == [("street:near pike", "Near Pike", 1), ("street:far pike", "Far Pike", 1), ("street:elm street", "Elm Street", 3)]


def test_priorities():
    assert [ep.priority(h) for h in ("motorway_link", "trunk", "primary", "secondary_link", "tertiary", "residential")] == [1, 2, 3, 4, 5, 6]


def test_route_numbers_get_directions_right_after_them():
    rows = [("street:interstate 93", "Interstate 93", 1), ("street:u.s. 20", "U.S. 20", 2), ("street:route 2a", "Route 2A", 3),
            ("street:interstate 495", "Interstate 495", 3), ("street:elm street", "Elm Street", 6), ("street:interstate 93 south", "Interstate 93 South", 6)]
    out = ep.with_directions(rows)
    assert out[:3] == [("street:interstate 93", "Interstate 93", 1), ("street:interstate 93 north", "Interstate 93 North", 1),
                       ("street:interstate 93 south", "Interstate 93 South", 1)]
    assert [r[0] for r in out[3:6]] == ["street:u.s. 20", "street:u.s. 20 east", "street:u.s. 20 west"]
    assert sum(r[0].startswith("street:route 2a ") for r in out) == sum(r[0].startswith("street:interstate 495 ") for r in out) == 4
    assert out[-1][0] == "street:elm street" and len({r[0] for r in out}) == len(out)


def test_wav_names_are_unique_and_do_not_depend_on_order():
    rows = [("street:o'neil road", "O'neil Road", 1), ("street:o neil road", "O Neil Road", 2), ("street:route 2a", "Route 2A", 3)]
    assert [r[2] for r in ep.wav_names(rows)] == ["street_o_neil_road.wav", "street_o_neil_road_2.wav", "street_route_2a.wav"]


def test_phrase_list_matches_the_listening_page():
    listed = bv.read_lists([ROOT / "voice" / "phrases_priority.csv"])
    assert len(listed) == 244
    assert {k: t for k, (t, _) in listed.items()} == bv.app_phrases()
    assert all(f == ep.phrase_wav(k) for k, (_, f) in listed.items())
    assert (ep.phrase_wav("dist.quarterMile"), ep.phrase_wav("street:a-b c")) == ("dist.quarterMile.wav", "street_a_b_c.wav")


def phrase_list(tmp_path, *rows):
    p = tmp_path / "list.csv"
    p.write_text("key,text,file\n" + "\n".join(rows) + "\n")
    return p


def test_bad_lists_are_refused(tmp_path):
    for rows in (["man.turn_left,turn left,a.wav", "man.turn_right,turn right,A.wav"],
                 ["man.turn_left,turn left,a.wav", "man.turn_left,turn left,b.wav"],
                 ["man.turn_left,turn left,../a.wav"]):
        with pytest.raises(SystemExit):
            bv.read_lists([phrase_list(tmp_path, *rows)])


def test_swapped_sides_in_the_list_are_caught():
    phrases = {"man.turn_left": "turn left", "dist.ft1000": "In 1,000 feet"}
    assert bv.check_texts({"man.turn_left": ("Turn left.", "a.wav"), "dist.ft1000": ("in 1000 feet", "b.wav")}, phrases) == []
    assert len(bv.check_texts({"man.turn_left": ("Turn right.", "a.wav")}, phrases)) == 1


def tone(path, hz, seconds, rate=48000):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
        w.writeframes(b"".join(struct.pack("<h", int(12000 * math.sin(2 * math.pi * hz * i / rate))) for i in range(int(seconds * rate))))


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")
def test_build_speeds_up_keeps_pitch_and_records_real_durations(tmp_path):
    wavs = tmp_path / "wavs"
    wavs.mkdir()
    tone(wavs / "tl.wav", 440, 1.12)
    tone(wavs / "TR.WAV", 880, 2.24)
    tone(wavs / "stray.wav", 100, 0.5)
    csvs = [phrase_list(tmp_path, "man.turn_left,turn left,tl.wav", "man.turn_right,turn right,tr.wav", "man.merge,merge,none.wav")]
    out = tmp_path / "voicepack.zip"
    clips = bv.build(wavs, csvs, out, "Test")
    with zipfile.ZipFile(out) as z:
        manifest = json.loads(z.read("manifest.json"))
        assert manifest == {"format": 1, "name": "Test", "clips": clips}
        assert set(z.namelist()) == {"manifest.json", *(c["file"] for c in clips.values())}
        z.extractall(tmp_path / "x")
    assert set(clips) == {"man.turn_left", "man.turn_right"}
    for key, hz, length in (("man.turn_left", 440, 1.0), ("man.turn_right", 880, 2.0)):
        assert clips[key]["duration"] == pytest.approx(length, abs=0.06)
        raw = bv.subprocess.run(["ffmpeg", "-v", "error", "-i", str(tmp_path / "x" / clips[key]["file"]), "-ss", "0.2", "-t", "0.5", "-f", "s16le", "-"],
                                capture_output=True, check=True).stdout
        s = struct.unpack(f"<{len(raw) // 2}h", raw)
        crossings = sum(a < 0 <= b for a, b in zip(s, s[1:]))
        assert crossings / (len(s) / 44100) == pytest.approx(hz, rel=0.02)   # 12% faster, same pitch


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")
def test_silence_is_cut_only_when_asked(tmp_path):
    src = tmp_path / "a.wav"
    with wave.open(str(src), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
        quiet = bytes(2 * 14400)   # 0.3 s
        w.writeframes(quiet + b"".join(struct.pack("<h", int(12000 * math.sin(2 * math.pi * 440 * i / 48000))) for i in range(48000)) + quiet)
    assert bv.convert(src, tmp_path / "a.m4a")[0] == pytest.approx(1.6 / 1.12, abs=0.06)
    assert bv.convert(src, tmp_path / "b.m4a", trim=True)[0] == pytest.approx(1.1 / 1.12, abs=0.06)


def level_tone(path, seconds, amplitude, hz=440, rate=48000):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
        w.writeframes(b"".join(struct.pack("<h", int(amplitude * math.sin(2 * math.pi * hz * i / rate))) for i in range(int(seconds * rate))))


def test_gain_respects_peak_silence_and_boost_limits():
    assert bv.gain_for(-17, -0.5) == pytest.approx(-6)
    assert bv.gain_for(-30, -4) == pytest.approx(2.5)      # +7 dB would clip: the peak limit wins
    assert bv.gain_for(-60, -50) == bv.MAX_BOOST
    assert bv.gain_for(-70, -80) == bv.gain_for(float("-inf"), float("-inf")) == 0


def test_speed_values():
    assert bv.speed_value("1.0") == 1 and bv.SPEED == 1.12
    for bad in ("0", "-1", "3", "nan", "inf", "fast"):
        with pytest.raises(bv.argparse.ArgumentTypeError):
            bv.speed_value(bad)


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")
def test_speed_changes_only_the_length(tmp_path):
    src = tmp_path / "a.wav"
    level_tone(src, 1.5, 12000)
    before = src.read_bytes()
    assert bv.convert(src, tmp_path / "a.m4a")[0] == pytest.approx(1.5 / 1.12, abs=0.06)
    assert bv.convert(src, tmp_path / "b.m4a", speed=1.0)[0] == pytest.approx(1.5, abs=0.03)
    assert src.read_bytes() == before


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")
@pytest.mark.parametrize("seconds", [0.2, 0.35, 1.0, 4.0])
@pytest.mark.parametrize("amplitude", [4000, 32000])
def test_normalize_matches_loudness_even_for_very_short_clips(tmp_path, seconds, amplitude):
    src, dst = tmp_path / "a.wav", tmp_path / "a.m4a"
    level_tone(src, seconds, amplitude)
    before = src.read_bytes()
    bv.convert(src, dst, speed=1.0, normalize=True)
    assert bv.loudness(dst) == pytest.approx(-23, abs=1)
    assert bv.ebur128(dst, "Peak") <= -1.5
    assert src.read_bytes() == before and sorted(p.name for p in tmp_path.iterdir()) == ["a.m4a", "a.wav"]


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")
def test_normalize_keeps_a_peaky_clip_under_the_limit_and_silence_silent(tmp_path):
    src = tmp_path / "clicks.wav"
    with wave.open(str(src), "wb") as w:   # full-scale clicks over silence: loud peaks, low loudness
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
        w.writeframes(b"".join(struct.pack("<h", 32767 if i % 12000 < 4 else 0) for i in range(48000)))
    bv.convert(src, tmp_path / "clicks.m4a", speed=1.0, normalize=True)
    assert bv.ebur128(tmp_path / "clicks.m4a", "Peak") <= -1.5
    level_tone(tmp_path / "quiet.wav", 0.5, 0)
    bv.convert(tmp_path / "quiet.wav", tmp_path / "quiet.m4a", speed=1.0, normalize=True)
    assert bv.ebur128(tmp_path / "quiet.m4a", "Peak") < -60
