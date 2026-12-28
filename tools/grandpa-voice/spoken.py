"""Numbers as a person says them. Used for what he reads and for comparing it with what the listening model heard."""
import re

ONES = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split()
TENS = "zero ten twenty thirty forty fifty sixty seventy eighty ninety".split()
ORD = {"one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth", "nine": "ninth", "twelve": "twelfth"}


def cardinal(n):
    if n < 20: return ONES[n]
    if n < 100: return TENS[n // 10] + ("-" + ONES[n % 10] if n % 10 else "")
    if n < 1000: return ONES[n // 100] + " hundred" + (" " + cardinal(n % 100) if n % 100 else "")
    for size, name in ((10**9, "billion"), (10**6, "million"), (1000, "thousand")):
        if n >= size: return cardinal(n // size) + " " + name + (" " + cardinal(n % size) if n % size else "")


def ordinal(n):
    head, sep, last = re.match(r"(.*?)([ -]?)([a-z]+)$", cardinal(n)).groups()
    last = ORD.get(last) or (last[:-1] + "ieth" if last.endswith("y") else last + "th")
    return head + sep + last


def year(n):
    if 2000 <= n < 2010 or n % 1000 == 0: return cardinal(n)
    hi, lo = n // 100, n % 100
    if lo == 0: return cardinal(hi) + " hundred"
    return cardinal(hi) + " " + ("oh " + ONES[lo] if lo < 10 else cardinal(lo))


def plural(words):
    return words[:-1] + "ies" if words.endswith("y") else words + "es" if words.endswith("x") else words + "s"


def spoken(text):
    t = text
    for a, b in (("½", "a half"), ("¼", "a quarter"), ("¾", "three quarters")): t = re.sub(r"(\d)\s?" + a, r"\1 and " + b, t).replace(a, b)
    t = re.sub(r"#(?=\d)", "number ", t); t = re.sub(r"\bNo\. ?(?=\d)", "number ", t)
    t = re.sub(r"(?<=\d) mi\b", " miles", t); t = re.sub(r"\baka\b", "also known as", t)
    t = re.sub(r"(?<=[A-Za-z])/(?=[A-Za-z])", " and ", t); t = re.sub(r"[‘’'](?=\d0s\b)", "", t)
    t = re.sub(r"\bWorld War II\b", "World War Two", t).replace("World War I ", "World War One ")
    t = re.sub(r"\b([A-Z][a-z]+) II\b", r"\1 Two", t); t = re.sub(r"\b([A-Z][a-z]+) III\b", r"\1 the Third", t)
    t = re.sub(r"\bSt\.(?= [A-Z])", "Saint", t)
    t = re.sub(r"\bDr\.(?= [A-Z])", "Doctor", t); t = re.sub(r"\bMt\.(?= [A-Z])", "Mount", t)
    t = re.sub(r"\bMr\.(?= [A-Z])", "Mister", t); t = re.sub(r"\bMrs\.(?= [A-Z])", "Missus", t)
    t = t.replace("R2-D2", "R two D two").replace("LSTs", "L S Tees")
    t = re.sub(r"\b(January|February|March|April|May|June|July|August|September|October|November|December) (\d{1,2})\b(?!,\d)",
               lambda m: f"{m[1]} {ordinal(int(m[2]))}", t)
    t = re.sub(r"\b(\d{1,3}(?:,\d{3})*)-(foot|mile|pound|acre|seat|year|yard|car|ton|room|story|page|day)\b", lambda m: cardinal(int(m[1].replace(",", ""))) + " " + m[2], t)
    t = re.sub(r"\b(LST|USS|HMS|MIT)\b", lambda m: " ".join(m[1]) if m[1] != "MIT" else "M I T", t)
    t = re.sub(r"\bLST-|(?<=L S T)-(?=\d)", " ", t)
    t = re.sub(r"\b([A-Z])-?(\d{1,3})(s?)\b", lambda m: f"{m[1]} {plural(cardinal(int(m[2]))) if m[3] else cardinal(int(m[2]))}", t)
    t = re.sub(r"\b(\d{1,2}):(\d\d)\b", lambda m: cardinal(int(m[1])) + " " + (cardinal(int(m[2])) if m[2] != "00" else "o'clock"), t)
    t = re.sub(r"\$(\d[\d,]*(?:\.\d+)?)( (?:million|billion|thousand))?", lambda m: f"{m[1]}{m[2] or ''} dollars", t)
    t = re.sub(r"(\d)%", r"\1 percent", t)
    t = re.sub(r"\b(\d{1,3}(?:,\d{3})+)\b", lambda m: m[1].replace(",", "") + "#", t)      # 1,880 is a count, 1880 a year
    t = re.sub(r"\b(\d+)#", lambda m: cardinal(int(m[1])), t)
    t = re.sub(r"\b(1[0-9]|20)(\d0)s\b", lambda m: plural(year(int(m[1] + m[2]))), t)
    t = re.sub(r"\b(\d+)(?:st|nd|rd|th)\b", lambda m: ordinal(int(m[1])), t)
    t = re.sub(r"\b(\d+)\.(\d+)\b", lambda m: cardinal(int(m[1])) + " point " + " ".join(ONES[int(d)] for d in m[2]), t)
    t = re.sub(r"\b(1[1-9]\d\d|20\d\d)\b(?!-(?:foot|mile|pound|acre|seat|year))", lambda m: year(int(m[1])), t)
    t = re.sub(r"\b(\d)0s\b", lambda m: plural(cardinal(int(m[1]) * 10)), t)
    return re.sub(r"\d+", lambda m: cardinal(int(m[0])), t)


if __name__ == "__main__":
    import sys
    for line in sys.stdin: print(spoken(line.rstrip("\n")))
