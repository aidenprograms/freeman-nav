#!/usr/bin/env python3
"""Tests for the story recordings. `--render` also renders one real line and listens to it (needs requirements.txt)."""
import json, os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check import compare
from spoken import spoken


def test_numbers():
    for a, b in {
        "In 1880, 1905, 2008 and 2011.": "In eighteen eighty, nineteen oh five, two thousand eight and twenty eleven.",
        "6,242 planes": "six thousand two hundred forty-two planes", "On June 4, 1877,": "On June fourth, eighteen seventy-seven,",
        "the 1920s": "the nineteen twenties", "the 54th": "the fifty-fourth", "5.2 miles": "five point two miles",
        "2½ miles": "two and a half miles", "the Weston/Waltham line": "the Weston and Waltham line", "I-64": "I sixty-four", "World War II": "World War Two", "a 1,000-year lease": "a one thousand year lease", "St. Louis": "Saint Louis"}.items():
        assert spoken(a) == b, (a, spoken(a))


def test_good_recordings_pass():
    assert compare("The Wabash River flooded in 1913.", "The Wabasch River flooded in nineteen thirteen.")[0]
    assert compare("It was 3.5 miles, not 4.", "It was 3.5 miles, not 4.")[0]
    assert compare("It was 4:37 in the morning. She won.", "It was 4.37 in the morning. She 1.")[0]
    assert compare("Johnny Gruelle was born in Arcola.", "Johnny Gruel was born in Arcola.")[0]


def test_wrong_recordings_fail():
    assert not compare("The bridge opened in 1913.", "The bridge opened in 1930.")[0]
    assert not compare("It was not the first.", "It was the first.")[0]
    assert not compare("They came from the north.", "They came from the south.")[0]
    assert not compare("He never found the gold in the river.", "He never found the goat in the kitchen.")[0]
    assert not compare("The old school is still standing.", "The old school")[0]
    assert not compare("They did reside near the pond.", "They didn't reside near the pond.")[0]
    assert not compare("The mill burned down.", "")[0]


def test_a_failed_line_keeps_the_whole_story_out():
    import story_voice as v
    from types import SimpleNamespace as N
    with tempfile.TemporaryDirectory() as d:
        st, new, out = (os.path.join(d, x) for x in ("st", "new", "out")); os.makedirs(st); os.makedirs(new + "/clips")
        story = lambda i, *l: {"id": i, "long": list(l), "short": []}
        json.dump({"region": "r", "stories": [story("a", "One.", "Two."), story("b", "Three.")]}, open(st + "/r.json", "w"))
        for t in ("One.", "Three."): open(f"{new}/clips/{v.key(t)}.m4a", "wb").write(b"x")
        json.dump({"clips": {v.key("One."): 1, v.key("Three."): 1}, "failed": {v.key("Two."): {}}}, open(new + "/result-1.json", "w"))
        v.pack(N(stories=st, have=d + "/none", new=new, out=out))
        ix = v.index_of(out + "/r.zip")
        assert ix["ready"] == [v.key("Three.")] and ix["failed"] == [v.key("Two.")]
        # Nothing left to record, until the text changes.
        v.plan(N(stories=st, have=out, out=d + "/todo", limit=0, redo=False)); assert open(d + "/todo").read() == ""
        json.dump({"region": "r", "stories": [story("a", "One.", "Two!"), story("b", "Three.")]}, open(st + "/r.json", "w"))
        v.plan(N(stories=st, have=out, out=d + "/todo", limit=0, redo=False)); assert open(d + "/todo").read() == f"{v.key('Two!')}\tTwo!\n"


def render_one_line():
    import story_voice as v
    from types import SimpleNamespace as N
    with tempfile.TemporaryDirectory() as d:
        t = "The great flood of 1913 took most of the town."
        open(d + "/todo", "w").write(f"{v.key(t)}\t{t}\n")
        v.render(N(todo=d + "/todo", out=d, shard="1/1", minutes=0, model="small.en"))
        assert os.path.getsize(f"{d}/clips/{v.key(t)}.m4a") > 5000


if __name__ == "__main__":
    for name, f in list(globals().items()):
        if name.startswith("test_"): f(); print("ok", name)
    if "--render" in sys.argv: render_one_line(); print("ok one real line")
