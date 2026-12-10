#!/usr/bin/env python3
"""Summarises a MetaTrader 4/5 Strategy Tester HTML report.

  mt_report.py REPORT.htm [--json OUT.json] [--quiet]

Prints a short summary and optionally writes the figures as JSON. Works on the
English reports of MT4 (ANSI/UTF-8) and MT5 (UTF-16). Exit 1 if the file is
not a tester report.
"""

import argparse
import html
import json
import re
import sys
from html.parser import HTMLParser


class Cells(HTMLParser):
  """Collects table rows as lists of cell texts."""

  def __init__(self):
    super().__init__(convert_charrefs=True)
    self.rows, self.row, self.cell, self.title = [], None, None, ""
    self.in_title = False

  def handle_starttag(self, tag, attrs):
    if tag == "tr":
      self.row = []
    elif tag in ("td", "th") and self.row is not None:
      self.cell = []
    elif tag == "title":
      self.in_title = True

  def handle_endtag(self, tag):
    if tag in ("td", "th") and self.cell is not None and self.row is not None:
      self.row.append(" ".join("".join(self.cell).split()))
      self.cell = None
    elif tag == "tr" and self.row is not None:
      cells = [c for c in self.row if c]
      if cells:
        self.rows.append(cells)
      self.row = None
    elif tag == "title":
      self.in_title = False

  def handle_data(self, data):
    if self.cell is not None:
      self.cell.append(data)
    if self.in_title:
      self.title += data


def decode(raw):
  if raw[:2] in (b"\xff\xfe", b"\xfe\xff"):
    return raw.decode("utf-16")
  try:
    return raw.decode("utf-8")
  except UnicodeDecodeError:
    return raw.decode("cp1252", errors="replace")


def pairs(rows):
  """label -> value from rows like [label, value, label, value] or [prefix, label, value, ...]."""
  kv = {}
  for r in rows:
    prefix = ""
    if len(r) % 2 == 1 and len(r) > 1:
      prefix, r = r[0] + " ", r[1:]
    for i in range(0, len(r) - 1, 2):
      key = (prefix + r[i]).rstrip(":").strip().lower()
      kv.setdefault(key, r[i + 1])
  return kv


NUM = r"-?\d[\d ]*(?:\.\d+)?"


def num(s, index=0):
  if s is None:
    return None
  found = re.findall(NUM, s.replace(" ", " "))
  if len(found) <= index:
    return None
  v = float(found[index].replace(" ", ""))
  return int(v) if v.is_integer() and "." not in found[index] else v


def paren_num(s):
  m = re.search(r"\(([^)]*)\)", s or "")
  return num(m.group(1)) if m else None


def first(kv, *keys):
  for k in keys:
    if k in kv:
      return kv[k]
  return None


def summarise(path):
  p = Cells()
  p.feed(decode(open(path, "rb").read()))
  kv = pairs(p.rows)
  if not any(k in kv for k in ("total net profit", "initial deposit")):
    return None
  mt5 = "balance drawdown maximal" in kv
  s = {
    "platform": "MT5" if mt5 else "MT4",
    "expert": first(kv, "expert") or html.unescape(p.title.split(":", 1)[-1]).strip(),
    "symbol": first(kv, "symbol"),
    "period": first(kv, "period"),
    "model": first(kv, "model"),
    "parameters": first(kv, "parameters", "inputs"),
    "bars": num(first(kv, "bars in test", "bars")),
    "ticks": num(first(kv, "ticks modelled", "ticks")),
    "quality": first(kv, "modelling quality", "history quality"),
    "initial_deposit": num(first(kv, "initial deposit")),
    "net_profit": num(first(kv, "total net profit")),
    "gross_profit": num(first(kv, "gross profit")),
    "gross_loss": num(first(kv, "gross loss")),
    "profit_factor": num(first(kv, "profit factor")),
    "expected_payoff": num(first(kv, "expected payoff")),
    "total_trades": num(first(kv, "total trades")),
    "profit_trades": num(first(kv, "profit trades (% of total)")),
    "win_rate_pct": paren_num(first(kv, "profit trades (% of total)")),
    "short_trades": num(first(kv, "short positions (won %)", "short trades (won %)")),
    "long_trades": num(first(kv, "long positions (won %)", "long trades (won %)")),
    "largest_profit_trade": num(first(kv, "largest profit trade")),
    "largest_loss_trade": num(first(kv, "largest loss trade")),
  }
  if mt5:
    dd = first(kv, "equity drawdown maximal")
    s.update({
      "max_drawdown": num(dd), "max_drawdown_pct": paren_num(dd),
      "balance_max_drawdown": num(first(kv, "balance drawdown maximal")),
      "recovery_factor": num(first(kv, "recovery factor")),
      "sharpe_ratio": num(first(kv, "sharpe ratio")),
    })
  else:
    dd = first(kv, "maximal drawdown")
    s.update({
      "max_drawdown": num(dd), "max_drawdown_pct": paren_num(dd),
      "absolute_drawdown": num(first(kv, "absolute drawdown")),
      "mismatched_chart_errors": num(first(kv, "mismatched charts errors")),
    })
  if s["initial_deposit"] is not None and s["net_profit"] is not None:
    s["final_balance"] = round(s["initial_deposit"] + s["net_profit"], 2)
    s["return_pct"] = round(100.0 * s["net_profit"] / s["initial_deposit"], 2) if s["initial_deposit"] else None
  s["report"] = path
  return s


def show(s):
  f = lambda v, d="-": d if v is None else v
  lines = [
    f"{s['platform']} {f(s['expert'])}  {f(s['symbol'])}  {f(s['period'])}",
    f"model: {f(s['model'])}  quality: {f(s['quality'])}  bars: {f(s['bars'])}  ticks: {f(s['ticks'])}",
    f"parameters: {f(s['parameters'])}",
    f"deposit {f(s['initial_deposit'])} -> net profit {f(s['net_profit'])} ({f(s.get('return_pct'))}%)  final {f(s.get('final_balance'))}",
    f"profit factor {f(s['profit_factor'])}  expected payoff {f(s['expected_payoff'])}  "
    f"max drawdown {f(s['max_drawdown'])} ({f(s['max_drawdown_pct'])}%)",
    f"trades {f(s['total_trades'])}  won {f(s['profit_trades'])} ({f(s['win_rate_pct'])}%)  "
    f"short {f(s['short_trades'])}  long {f(s['long_trades'])}  "
    f"largest win {f(s['largest_profit_trade'])}  largest loss {f(s['largest_loss_trade'])}",
  ]
  if s.get("mismatched_chart_errors"):
    lines.append(f"WARNING: {s['mismatched_chart_errors']} mismatched chart errors (history gaps)")
  print("\n".join(lines))


def main():
  ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
  ap.add_argument("report")
  ap.add_argument("--json", help="write the summary as JSON to this file ('-' = stdout)")
  ap.add_argument("--quiet", action="store_true", help="no text summary")
  a = ap.parse_args()
  s = summarise(a.report)
  if s is None:
    print(f"{a.report}: not a Strategy Tester report", file=sys.stderr)
    sys.exit(1)
  if not a.quiet:
    show(s)
  if a.json:
    text = json.dumps(s, indent=2, ensure_ascii=False)
    if a.json == "-":
      print(text)
    else:
      with open(a.json, "w", encoding="utf-8") as fh:
        fh.write(text + "\n")


if __name__ == "__main__":
  main()
