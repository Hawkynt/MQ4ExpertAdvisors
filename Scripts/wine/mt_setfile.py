#!/usr/bin/env python3
"""Writes the expert input file the Strategy Tester reads for one run.

  mt_setfile.py --mt 4|5 --out FILE [--set IN.set] [--param K=V ...] [--deposit N --currency C]

IN.set may be an MT4 set (K=V plus K,F=/K,1=/K,2=/K,3= lines) or an MT5 set
(K=V||start||step||stop||Y/N, usually UTF-16); only the values are taken, all
inputs are written as fixed (not optimised). MT4 output also carries the
deposit/currency block the MT4 tester only takes from this file.
"""

import argparse
import sys


def read_set(path):
  raw = open(path, "rb").read()
  text = raw.decode("utf-16") if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else raw.decode("utf-8", errors="replace")
  values = {}
  for line in text.splitlines():
    line = line.strip()
    if not line or line.startswith((";", "#", "<")) or "=" not in line:
      continue
    key, value = line.split("=", 1)
    if "," in key:  # MT4 optimisation lines K,F= K,1= ...
      continue
    values[key.strip()] = value.split("||", 1)[0].strip()
  return values


def main():
  ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
  ap.add_argument("--mt", choices=["4", "5"], required=True)
  ap.add_argument("--out", required=True)
  ap.add_argument("--set")
  ap.add_argument("--param", action="append", default=[])
  ap.add_argument("--deposit", default="10000")
  ap.add_argument("--currency", default="USD")
  a = ap.parse_args()

  values = read_set(a.set) if a.set else {}
  for p in a.param:
    if "=" not in p:
      sys.exit(f"--param needs K=V, got '{p}'")
    k, v = p.split("=", 1)
    values[k.strip()] = v.strip()

  if a.mt == "4":
    lines = ["<common>", "positions=2", f"deposit={a.deposit}", f"currency={a.currency}",
             "fitnes=0", "genetic=0", "</common>", "<inputs>"]
    for k, v in values.items():
      lines += [f"{k}={v}", f"{k},F=0", f"{k},1={v}", f"{k},2=0", f"{k},3=0"]
    lines.append("</inputs>")
    data = ("\r\n".join(lines) + "\r\n").encode("cp1252", errors="replace")
  else:
    lines = [f"{k}={v}||{v}||0||{v}||N" for k, v in values.items()]
    data = "\ufeff".encode("utf-16-le") + ("\r\n".join(lines) + "\r\n").encode("utf-16-le")
  with open(a.out, "wb") as f:
    f.write(data)
  for k, v in values.items():
    print(f"{k}={v}")


if __name__ == "__main__":
  main()
