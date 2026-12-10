#!/usr/bin/env python3
"""Offline price history for the MetaTrader strategy testers.

Downloads Dukascopy's free M1 BID candles (one LZMA file per day, cached),
converts them to broker server time (AvaTrade: UTC) and writes

  mt4   MT4 history files (<data>/history/<server>/<SYMBOL><tf>.hst, format 401)
        for M1..MN1; the MT4 tester derives its tick model from the M1 file.
  csv   a plain M1 CSV (time;open;high;low;close;tickvol) e.g. for the MT5
        custom-symbol importer (ImportCustomSymbol.mq5).

The HST/symbols.raw layouts follow the public descriptions in
EA31337/FX-BT-Scripts (MIT).
"""

import argparse
import datetime as dt
import lzma
import os
import struct
import sys
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from zoneinfo import ZoneInfo

FEED = "https://datafeed.dukascopy.com/datafeed/{sym}/{y:04d}/{m:02d}/{d:02d}/BID_candles_min_1.bi5"
UTC = dt.timezone.utc
NY = ZoneInfo("America/New_York")

TIMEFRAMES = {"M1": 1, "M5": 5, "M15": 15, "M30": 30, "H1": 60, "H4": 240, "D1": 1440, "W1": 10080, "MN1": 43200}
THREE_DECIMALS = ("JPY", "XAU", "XAG", "RUB", "HUF")


def real_home():
  import pwd
  return pwd.getpwuid(os.getuid()).pw_dir


def cache_root():
  return os.environ.get("MT_HISTORY_CACHE") or os.path.join(real_home(), ".cache", "mt-history", "dukascopy")


def default_mt4_dir():
  """The MT4 data folder of the portable install in MT4_PREFIX (default ~/.wine-mt4)."""
  if os.environ.get("MT4_DIR"):
    return os.environ["MT4_DIR"]
  import glob
  prefix = os.environ.get("MT4_PREFIX") or os.path.join(real_home(), ".wine-mt4")
  found = sorted(glob.glob(os.path.join(prefix, "drive_c", "Program Files*", "*", "terminal.exe")))
  return os.path.dirname(found[0]) if found else None


def duka_decimals(sym):
  return 3 if any(t in sym for t in THREE_DECIMALS) else 5


_pace = {"lock": None, "next": 0.0, "interval": 1.0}


def pace():
  """Spaces request starts: the feed blocks clients that burst."""
  import threading
  if _pace["lock"] is None:
    _pace["lock"] = threading.Lock()
  with _pace["lock"]:
    now = time.monotonic()
    wait = _pace["next"] - now
    _pace["next"] = max(now, _pace["next"]) + _pace["interval"]
  if wait > 0:
    time.sleep(wait)


def fetch_day(sym, day, cache):
  """Returns the decompressed candle blob of one UTC day ('' for no data)."""
  path = os.path.join(cache, sym, f"{day:%Y}", f"{day:%m%d}_BID_m1.bi5")
  if os.path.exists(path):
    raw = open(path, "rb").read()
  else:
    url = FEED.format(sym=sym, y=day.year, m=day.month - 1, d=day.day)  # month is 0-based
    raw = None
    for attempt in range(10):  # the feed throttles bursts with 503 - back off and retry
      pace()
      try:
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        with urllib.request.urlopen(req, timeout=30) as r:
          raw = r.read()
        break
      except urllib.error.HTTPError as e:
        if e.code == 404:
          raw = b""
          break
      except (urllib.error.URLError, TimeoutError, ConnectionError):
        pass
      time.sleep(min(60, 2 * 2 ** attempt))
    if raw is None:
      return None  # reported by the caller; cached days are kept
    if day < dt.datetime.now(UTC).date():  # never cache an incomplete day
      os.makedirs(os.path.dirname(path), exist_ok=True)
      with open(path + ".part", "wb") as f:
        f.write(raw)
      os.replace(path + ".part", path)
  return lzma.decompress(raw) if raw else b""


def to_server_time(utc_ts, tz):
  """UTC epoch -> broker server epoch ('nyclose' = New York + 7h, i.e. UTC+2/+3)."""
  if tz == "utc":
    return utc_ts
  if tz == "nyclose":
    ny = dt.datetime.fromtimestamp(utc_ts, UTC).astimezone(NY)
    return utc_ts + int(ny.utcoffset().total_seconds()) + 7 * 3600
  return utc_ts + int(float(tz) * 3600)


def load_m1(sym, start, end, tz, decimals, jobs):
  """M1 bars [server_epoch, o, h, l, c, vol] for UTC dates start..end (exclusive)."""
  cache = cache_root()
  days = []
  d = start
  while d < end:
    days.append(d)
    d += dt.timedelta(days=1)
  scale = 10.0 ** decimals
  bars, failed = [], []
  with ThreadPoolExecutor(max_workers=jobs) as ex:
    for i, (day, blob) in enumerate(zip(days, ex.map(lambda x: fetch_day(sym, x, cache), days))):
      if blob is None:
        failed.append(day)
        continue
      base = int(dt.datetime(day.year, day.month, day.day, tzinfo=UTC).timestamp())
      for off, o, c, lo, hi, vol in struct.iter_unpack(">5if", blob):
        if vol <= 0:  # Dukascopy pads weekends/no-tick minutes with flat zero-volume candles
          continue
        bars.append([to_server_time(base + off, tz), o / scale, hi / scale, lo / scale, c / scale, max(1, int(round(vol)))])
      if sys.stderr.isatty() and (i % 30 == 0 or i == len(days) - 1):
        print(f"\r  {sym}: {i + 1}/{len(days)} days", end="", file=sys.stderr)
  if sys.stderr.isatty():
    print(file=sys.stderr)
  if failed:
    sys.exit(f"{len(failed)} day(s) could not be downloaded ({', '.join(map(str, failed[:5]))}"
             f"{' ...' if len(failed) > 5 else ''}); the feed is throttling - re-run the same command later, "
             f"finished days are cached in {cache}")
  bars.sort(key=lambda b: b[0])
  return bars


def bucket(ts, minutes):
  if minutes < 1440:
    return ts - ts % (minutes * 60)
  t = dt.datetime.fromtimestamp(ts, UTC)
  if minutes == 1440:
    return int(dt.datetime(t.year, t.month, t.day, tzinfo=UTC).timestamp())
  if minutes == 10080:  # MT4 weeks start on Sunday
    d = dt.date(t.year, t.month, t.day) - dt.timedelta(days=(t.weekday() + 1) % 7)
    return int(dt.datetime(d.year, d.month, d.day, tzinfo=UTC).timestamp())
  return int(dt.datetime(t.year, t.month, 1, tzinfo=UTC).timestamp())


def aggregate(m1, minutes):
  if minutes == 1:
    return m1
  out = []
  for ts, o, h, l, c, v in m1:
    k = bucket(ts, minutes)
    if out and out[-1][0] == k:
      b = out[-1]
      b[2] = max(b[2], h)
      b[3] = min(b[3], l)
      b[4] = c
      b[5] += v
    else:
      out.append([k, o, h, l, c, v])
  return out


def symbol_digits(data_dir, server, symbol):
  path = os.path.join(data_dir, "history", server, "symbols.raw")
  if not os.path.exists(path):
    path = os.path.join(data_dir, "history", "default", "symbols.raw")
  if os.path.exists(path):
    raw = open(path, "rb").read()
    for i in range(0, len(raw) - 1935, 1936):
      if raw[i:i + 12].split(b"\0")[0].decode("latin-1") == symbol:
        return struct.unpack_from("<I", raw, i + 104)[0], True
  return None, False


def write_hst(path, symbol, minutes, digits, bars):
  hdr = struct.pack("<i64s12siiii52s", 401, b"(C)opyright 2003, MetaQuotes Software Corp.",
                    symbol.encode()[:11], minutes, digits, int(time.time()), 0, b"")
  assert len(hdr) == 148
  with open(path + ".part", "wb") as f:
    f.write(hdr)
    for ts, o, h, l, c, v in bars:
      f.write(struct.pack("<qddddqiq", ts, round(o, digits), round(h, digits), round(l, digits), round(c, digits), v, 0, 0))
  os.replace(path + ".part", path)


def parse_date(s):
  return dt.datetime.strptime(s.replace(".", "-"), "%Y-%m-%d").date()


def main():
  ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
  ap.add_argument("target", choices=["mt4", "csv"])
  ap.add_argument("--symbol", required=True, help="symbol name in the terminal, e.g. EURUSD")
  ap.add_argument("--source-symbol", help="Dukascopy instrument if different (default: --symbol)")
  ap.add_argument("--from", dest="date_from", required=True, help="first day, YYYY-MM-DD")
  ap.add_argument("--to", dest="date_to", required=True, help="last day (inclusive), YYYY-MM-DD")
  ap.add_argument("--tz", default="utc", help="server time: utc (AvaTrade), nyclose (UTC+2/+3 brokers), or hours e.g. 2")
  ap.add_argument("--decimals", type=int, help="Dukascopy price decimals (default: 3 for JPY/XAU/XAG, else 5)")
  ap.add_argument("--data-dir", help="MT4 data folder (default: the portable install in ~/.wine-mt4)")
  ap.add_argument("--server", default="default", help="history sub-folder (default: 'default' = no login)")
  ap.add_argument("--timeframes", default=",".join(TIMEFRAMES), help="comma list of " + ",".join(TIMEFRAMES))
  ap.add_argument("--out", help="output file (target csv)")
  ap.add_argument("--jobs", type=int, default=4, help="parallel downloads (default 4)")
  ap.add_argument("--interval", type=float, default=1.0, help="minimum seconds between requests (default 1)")
  a = ap.parse_args()

  _pace["interval"] = a.interval
  src = (a.source_symbol or a.symbol).upper()
  decimals = a.decimals if a.decimals is not None else duka_decimals(src)
  start, end = parse_date(a.date_from), parse_date(a.date_to) + dt.timedelta(days=1)
  # one extra UTC day on each side so the server-time shift does not cut the edges
  m1 = load_m1(src, start - dt.timedelta(days=1), end + dt.timedelta(days=1), a.tz, decimals, a.jobs)
  lo = int(dt.datetime(start.year, start.month, start.day, tzinfo=UTC).timestamp())
  hi = int(dt.datetime(end.year, end.month, end.day, tzinfo=UTC).timestamp())
  m1 = [b for b in m1 if lo <= b[0] < hi]
  if not m1:
    sys.exit(f"no data for {src} {start}..{end} (unknown instrument or market closed)")
  first = dt.datetime.fromtimestamp(m1[0][0], UTC)
  last = dt.datetime.fromtimestamp(m1[-1][0], UTC)

  if a.target == "csv":
    out = a.out or f"{a.symbol}_M1.csv"
    with open(out, "w", newline="\n") as f:
      for ts, o, h, l, c, v in m1:
        f.write(f"{dt.datetime.fromtimestamp(ts, UTC):%Y.%m.%d %H:%M};{o:.{decimals}f};{h:.{decimals}f};{l:.{decimals}f};{c:.{decimals}f};{v}\n")
    print(f"{out}: {len(m1)} M1 bars {first:%Y-%m-%d %H:%M} .. {last:%Y-%m-%d %H:%M} (server time, {a.tz})")
    return

  a.data_dir = a.data_dir or default_mt4_dir()
  if not a.data_dir:
    sys.exit("no MT4 install found - pass --data-dir")
  digits, known = symbol_digits(a.data_dir, a.server, a.symbol)
  if not known:
    print(f"warning: {a.symbol} not in symbols.raw - the tester will refuse it until the terminal knows the symbol", file=sys.stderr)
    digits = decimals
  hist = os.path.join(a.data_dir, "history", a.server)
  os.makedirs(hist, exist_ok=True)
  for name in a.timeframes.split(","):
    minutes = TIMEFRAMES[name.strip().upper()]
    bars = aggregate(m1, minutes)
    write_hst(os.path.join(hist, f"{a.symbol}{minutes}.hst"), a.symbol, minutes, digits, bars)
    print(f"{a.symbol}{minutes}.hst: {len(bars)} bars")
  # cached tester tick files of this symbol are stale now
  fxt_dir = os.path.join(a.data_dir, "tester", "history")
  if os.path.isdir(fxt_dir):
    for f in os.listdir(fxt_dir):
      if f.upper().startswith(a.symbol.upper()) and f.lower().endswith(".fxt"):
        os.remove(os.path.join(fxt_dir, f))
  print(f"{a.symbol}: {len(m1)} M1 bars {first:%Y-%m-%d %H:%M} .. {last:%Y-%m-%d %H:%M} server time ({a.tz}), digits={digits} -> {hist}")


if __name__ == "__main__":
  main()
