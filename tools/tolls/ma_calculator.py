"""Ask MassDOT's own EZDriveMA toll calculator (https://www.ezdrivema.com/TollCalculator) for Mass Pike prices.

Used to write and check tolls/src/massdot.json by hand; the app never calls it. Polite: one request every
2 seconds, a User-Agent naming the project, and only the calculator form the site offers to the public.

  python3 tools/tolls/ma_calculator.py Entry_13 Exit_26            # one trip, all three payment types
"""
import html, http.cookiejar, json, re, sys, time, urllib.parse, urllib.request

URL = "https://www.ezdrivema.com/TollCalculator"
UA = "FreemanNav-tolls/1.0 (+https://github.com/aidenprograms/freeman-nav)"
PAY = {"ezpass_ma": "4", "ezpass_other": "3", "plate": "2"}
_jar = http.cookiejar.CookieJar()
_op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(_jar))
_last = [0.0]


def _get(data=None):
    wait = 2 - (time.time() - _last[0])
    if wait > 0:
        time.sleep(wait)
    req = urllib.request.Request(URL, data=data, headers={"User-Agent": UA})
    with _op.open(req, timeout=60) as r:
        _last[0] = time.time()
        return r.read().decode("utf-8", "replace")


def _fields(page):
    return {n: html.unescape(v) for n, v in re.findall(r'<input[^>]*name="(__[A-Z]+)"[^>]*value="([^"]*)"', page)}


def price(entry, exit_, pay, page=None):
    page = page or _get()
    form = _fields(page)
    form.update({
        "dnn$ctr1341$View$ddlEntry": entry, "dnn$ctr1341$View$ddlExit": exit_,
        "dnn$ctr1341$View$ddlAxleType": "1", "dnn$ctr1341$View$ddlPaymethod": PAY[pay],
        "dnn$ctr1341$View$btnSubmit": "Submit",
    })
    out = _get(urllib.parse.urlencode(form).encode())
    text = re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", re.sub(r"<script.*?</script>", "", out, flags=re.S))))
    m = re.search(r"Toll Rates for Mass Turnpike.*?Submit(.*?)(?:Copyright|How EZDriveMA)", text)
    return text if m is None else m.group(1).strip(), out


if __name__ == "__main__":
    for pay in PAY:
        result, _ = price(sys.argv[1], sys.argv[2], pay)
        print(pay, "|", result[:400])


def both_ways(entry, exit_, pay):
    """(eastbound, westbound) toll in dollars for a trip between two interchanges, None where not offered."""
    _, raw = price(entry, exit_, pay)
    err = re.search(r'id="dnn_ctr1341_View_lblError"[^>]*>([^<]*)', raw)
    out = []
    for b in ("EB", "WB"):
        m = re.search(r'id="dnn_ctr1341_View_lblToll%s">\s*\$?([0-9.]+)' % b, raw)
        out.append(float(m.group(1)) if m else None)
    if out == [None, None] and err and err.group(1).strip():
        raise ValueError(err.group(1).strip())
    return tuple(out)
