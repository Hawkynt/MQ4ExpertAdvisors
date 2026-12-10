# MetaTrader under Wine (Linux)

Command-line compile and Strategy-Tester runs for AvaTrade's MetaTrader 4 and 5
on Linux, headless. Tested on Arch Linux with Wine 11.22, MT4 build 1492 and
MT5 build 6388.

| Script               | Purpose                                                              |
| -------------------- | -------------------------------------------------------------------- |
| `mt-setup.sh`        | creates the Wine prefixes, downloads and silently installs MT4/MT5   |
| `mql-compile.sh`     | compiles `.mq4`/`.mq5` with MetaEditor, prints the log, fails on errors |
| `mt-backtest.sh`     | runs one tester pass headless, writes the report plus a JSON summary |
| `mt_history.py`      | imports free Dukascopy M1 history into MT4 (or CSV for MT5)          |
| `mt_report.py`       | summarises a tester report (MT4 or MT5) as text and JSON             |
| `mt_setfile.py`      | writes the tester's input file from a `.set` and `--param` overrides |
| `mt-common.sh`       | shared helpers (paths, Xvfb, locking)                                |

The root `build.sh` and `test.sh` wrap the compile and backtest scripts.

## Setup

```bash
Scripts/wine/mt-setup.sh --install-deps      # both terminals; or: mt-setup.sh 4
```

- Needs `wine`, `xorg-server-xvfb`, `xdotool`, `python`, `curl`.
- Installers: AvaTrade's broker builds on MetaQuotes' CDN,
  `https://download.mql5.com/cdn/web/ava.trade.ltd/mt4/ava4setup.exe` and
  `.../mt5/ava5setup.exe`. A download is only run if it is a PE file signed by
  MetaQuotes Ltd.
- Prefixes: `~/.wine-mt4` (MT4 is 32-bit, runs through WoW64) and
  `~/.wine-mt5`, both 64-bit. Override with `MT4_PREFIX`/`MT5_PREFIX`.
- The terminals run with `/portable`, so the data folder is the install folder,
  e.g. `~/.wine-mt4/drive_c/Program Files (x86)/Ava Trader MT4 Terminal`.
- Every tool starts its own Xvfb; set `MT_DISPLAY=:0` to watch on a real display.
- The tools force `LC_ALL=C.UTF-8`, which makes the terminals use English, so
  reports parse the same on any desktop locale. `winebrowser` is disabled so no
  terminal dialog can open web pages.

## Compile

```bash
Scripts/wine/mql-compile.sh Experts/TrailingStop.mq4
Scripts/wine/mql-compile.sh -q Experts Indicators          # every source below the folders
Scripts/wine/mql-compile.sh --inc ~/MyMQL4 --log build.log Experts/Foo.mq4
```

`.mq4` goes to MT4, `.mq5` to MT5 (`--mt` overrides). The binary lands next to
the source. Exit 1 if any source reports errors or produces no binary.
MetaEditor under Wine cannot take paths with spaces, so the script reaches the
project through a space-free symlink in `C:\mqlsrc`; relative includes like
`../Libraries/Foo.mqh` keep working because the alias points at the git root.

## Backtest

```bash
Scripts/wine/mt-backtest.sh --expert Experts/TrailingStop.mq4 \
  --symbol EURUSD --period H1 --from 2020.01.01 --to 2020.12.31 \
  --model every-tick --deposit 10000 --param TrailingPips=12 --out TestReports
```

Sources are compiled first; `.ex4`/`.ex5` are copied into the terminal. Inputs
come from `--set FILE` (a tester `.set`) and `--param K=V` overrides; MT4 also
takes the deposit/currency from that generated file. The terminal is started
with a `[Tester]` config (`TestShutdownTerminal`/`ShutdownTerminal`), the
script waits for it to exit (`--timeout`, default 3600 s), then moves the
report to `--out` and prints a summary:

```
MT4 Moving Average  EURUSD (1 Lot= 100,000 EUR)  1 Hour (H1) 2020.01.08 02:00 - 2020.05.29 20:00 (2020.01.01 - 2020.05.31)
model: Every tick (the most precise method based on all available least timeframes)  quality: 86.50%  bars: 2568  ticks: 17326639
parameters: Lots=0.1; MaximumRisk=0.02; DecreaseFactor=3; MovingPeriod=12; MovingShift=6;
deposit 10000.0 -> net profit 975.14 (9.75%)  final 10975.14
profit factor 1.52  expected payoff 8.48  max drawdown 688.52 (5.98%)
trades 115  won 32 (27.83%)  short 70  long 45  largest win 414.74  largest loss -121.8
```

(MetaQuotes' stock "Moving Average" sample on imported Dukascopy M1 data.
`Experts/TrailingStop.mq4` only manages positions that already exist, so on
its own it trades nothing in the tester.)

Files per run: `<name>.htm` (report), `<name>.gif`/`.png` (balance chart),
`<name>.json` (figures for scripts), `<name>.log` (tester journal of this run).
`--json` prints the JSON instead of the text. `mt_report.py REPORT.htm --json -`
re-reads any saved report. `--expert NAME` without a path tests an expert that
is already in the terminal (e.g. the stock `"Moving Average"`).

Exit codes: 0 report, 1 no report (journal tail printed), 2 usage/setup,
3 MT5 without account, 4 timeout, 5 the tester found no history in the range
(`TestGenerator: no history data`). The tester starts trading only after about
100 warm-up bars, so the period line shows a later start than `--from`.

Models: MT4 `0` every tick, `1` control points, `2` open prices.
MT5 `0` every tick, `1` 1-minute OHLC, `2` open prices, `4` real ticks.

## History

The tester only sees what is in the terminal's history folder.

- **Bundled**: the MT4 installer ships H4 bars of EURUSD, GBPUSD, USDCHF and
  USDJPY (2009-12 to 2021-05) and the symbol specifications (`symbols.raw`) of
  AvaTrade's full list in `history/default`. Enough for H4 open-price tests.
- **Dukascopy import (offline)**: `mt_history.py` downloads Dukascopy's free M1
  BID candles (one file per day, cached in `~/.cache/mt-history`), stamps them
  in server time (AvaTrade's servers run on UTC; `--tz nyclose` for UTC+2/+3
  brokers) and writes M1 to MN1 `.hst` files:

  ```bash
  Scripts/wine/mt_history.py mt4 --symbol EURUSD --from 2020-01-01 --to 2020-12-31
  Scripts/wine/mt_history.py csv --symbol EURUSD --from 2020-01-01 --to 2020-12-31 --out EURUSD_M1.csv
  ```

  The MT4 data folder is found in `~/.wine-mt4` (`--data-dir` overrides).
  `--server` picks the history sub-folder: `default` while testing without
  login, the server name (e.g. `Ava-Demo`) once logged in. `--source-symbol`
  maps names (e.g. `--symbol GOLD --source-symbol XAUUSD`). The Dukascopy feed
  throttles: answers take 10-40 s and bursts get HTTP 503, so the downloader
  paces requests (`--jobs 4 --interval 1`) and retries; a fresh year of M1 takes
  roughly 30-60 minutes, cached years a few seconds. An import replaces the
  symbol's `.hst` files and drops its cached tester `.fxt`.
  Check: H4 highs/lows built from the import match the H4 sample bundled with
  the installer to a median of 1 point once the clocks are aligned (the sample
  itself is stamped UTC+1).
- **Broker download (needs login)**: once logged in to a demo account, the
  terminal fills `history/<server>` itself. MT5 downloads its own M1/tick
  history on demand for the tested range.

Quality and model:

| MT4 model      | uses                                   | quality with M1 import       |
| -------------- | -------------------------------------- | ---------------------------- |
| every tick     | ticks interpolated from M1 bars        | 86.5% on 5 months of EURUSD H1, at most 90% |
| control points | OHLC points of the next lower timeframe | coarse, fast; reported "n/a"  |
| open prices    | bar opens of the test period only      | "n/a"; only for EAs that act on new bars |

Real 99% tick modelling needs tick-based FXT files and is not implemented.
Offline, the spread is the snapshot in `symbols.raw` (e.g. EURUSD 19 points)
unless `--spread` fixes it; swaps and margins are the installer's snapshot
too. Dukascopy prices differ slightly from AvaTrade's feed - treat results as
strategy validation, not as a forecast of broker fills.

## Accounts

- **MT4 backtests need no login.** Without an account the terminal shows the
  "open an account" wizard and the login dialog; `mt-backtest.sh` closes both
  with Escape (`xdotool`) and the tester runs with the default environment.
- **MT5 backtests need an account**: without one the terminal logs
  `tester not started because the account is not specified` and quits.
- Neither terminal opens an AvaTrade demo without personal data: MT4's "new
  demo account" forwards to a web registration form, MT5's in-terminal form
  asks for name, birth date, e-mail and a verified phone number.

After registering a demo account with AvaTrade, put the logins into
`~/.config/mt-demo/accounts.ini` (created by `mt-setup.sh`, mode 600, outside
the repository - never commit it):

```ini
[mt4]
Login=12345678
Password=...
Server=Ava-Demo

[mt5]
Login=12345678
Password=...
Server=Ava-Demo 1-MT5
```

`mt-backtest.sh` then writes them into the `[Common]` section of the start-up
config (deleted after the run); `--offline` ignores them.
