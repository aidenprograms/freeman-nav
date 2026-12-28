"""Does the recording say the text? Compares it with what a free speech-to-text model heard."""
import difflib, re
from spoken import spoken

SAME = {"okay": "ok", "mister": "mr", "missus": "mrs", "saint": "st", "doctor": "dr", "till": "until", "mornin": "morning", "colour": "color",
        "gray": "grey", "theatre": "theater", "o": "oh", "won": "one", "too": "two"}
# A mistake on one of these changes the meaning, however alike it sounds.
STRICT = {"not", "no", "never", "none", "nobody", "without", "north", "south", "east", "west", "first", "last", "before", "after", "more", "less",
          "most", "least", "over", "under", "man", "woman", "men", "women", "free", "enslaved", "won", "lost"} | {w + "nt" for w in "did do does is was were are ca wo could would should has have had".split()}
NUMBERS = set("zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty "
              "thirty forty fifty sixty seventy eighty ninety hundred thousand million billion".split())


def words(t):
    t = spoken(t.replace("’", "'").replace("—", " ").replace("–", " ")).lower()
    t = re.sub(r"[{}*]", "", t).replace("-", " ")
    t = re.sub(r"\band\b(?= (?:%s))" % "|".join(NUMBERS), " ", re.sub(r"(hundred|thousand) and ", r"\1 ", t))
    w = re.findall(r"[a-z]+(?:'[a-z]+)?", t)
    out = []
    for x in w:
        x = SAME.get(x.replace("'", ""), x.replace("'", ""))
        out.append(x)
    return out


def sound(w):
    """Roughly how it sounds, so Wabash and Wabasch match."""
    w = re.sub(r"^kn", "n", re.sub(r"^wr", "r", w)).replace("ph", "f").replace("ck", "k").replace("sch", "sh").replace("gh", "")
    w = re.sub(r"c(?=[eiy])", "s", w).replace("c", "k").replace("q", "k").replace("x", "ks").replace("z", "s").replace("dg", "j")
    w = re.sub(r"(.)\1+", r"\1", w)
    return w[:1] + re.sub(r"[aeiouyhwr]", "", w[1:])


def alike(a, b):
    x, y = "".join(a), "".join(b)
    if x == y: return 1.0
    plain = difflib.SequenceMatcher(None, x, y, False).ratio()
    p, q = "".join(map(sound, a)), "".join(map(sound, b))
    return max(plain, difflib.SequenceMatcher(None, p, q, False).ratio() * 0.95 if min(len(p), len(q)) > 1 else 0)


def muddy(text, heard):
    """Words the model heard differently, however close. Not an error by itself: his accent does this. The recorder
    tries these again in standard pronunciation and keeps the clearest take."""
    a, b = words(text), words(heard)
    loose = lambda l: re.sub(r"(ing|in|s|ed)$", "", "".join(l))
    out = []
    for op, i, j, k, l in difflib.SequenceMatcher(None, a, b, False).get_opcodes():
        if op != "equal" and loose(a[i:j]) != loose(b[k:l]): out += a[i:j]
    return out


def compare(text, heard):
    """(ok, unclear words). Every difference has to be a spelling of the same sounds."""
    # The listening model writes "4:37" as "4.37".
    for h, m in re.findall(r"\b(\d{1,2}):(\d\d)\b", text): heard = heard.replace(f"{h}.{m}", f"{h}:{m}")
    heard = re.sub(r"\bRoman (?=\d)", "", heard)
    a, b = words(text), words(heard)
    names = {re.sub(r"\W", "", w).lower() for w in re.findall(r"(?<!^)(?<![.!?] )\b[A-Z][A-Za-z'’]+", text)}
    unclear, off = [], 0
    for op, i, j, k, l in difflib.SequenceMatcher(None, a, b, False).get_opcodes():
        if op == "equal": continue
        x, y = a[i:j], b[k:l]
        same = alike(x, y)
        limit = 0.5 if x and all(w in names for w in x) else 0.72
        changes = (STRICT | NUMBERS) & (set(x) ^ set(y))
        flipped = any(w.endswith("nt") or w in ("not", "no", "never", "cannot") for w in changes)     # did / didn't: never close enough
        if same < 1 and (same < limit or flipped or (changes and same < 0.9)):
            unclear += x or a[max(0, i - 1):i + 1]
        if same < 1: off += max(j - i, l - k)
    # Many near-misses in one line means it's muddy, even if each could be excused.
    if not unclear and off > max(2, 0.25 * len(a)): unclear = [w for w in a if w not in b]
    return not unclear, unclear
