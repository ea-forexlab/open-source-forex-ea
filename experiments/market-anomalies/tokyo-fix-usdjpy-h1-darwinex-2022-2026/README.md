# ForexLAB TokyoFix \(USDJPY\)

Experiment **tokyo-fix-usdjpy-h1-darwinex-2022-2026** · MT5 build 6410

## Hypothesis

A short USDJPY position opened near the Tokyo fixing may have a repeatable intraday effect after transaction costs.

## Trading logic

Short USDJPY at most once per Tokyo date during 00&#58;55 to 01&#58;10 UTC. Eligible dates are the 5th, 10th, 15th, 20th, 25th, 30th and last calendar day of each Tokyo month. Skip Saturday and Sunday without rescheduling. The settings use a 15-pip stop, a 2-pip entry spread ceiling and a scheduled exit at or after 02&#58;00 UTC.

## Test setup

- Symbol and timeframe: USDJPY\_TDS · H1
- Time zone: The supplied methodology describes server time UTC+02&#58;00 or UTC+03&#58;00 on the US DST schedule. Normalized trade timestamps use that convention.
- Data source: MT5 HTML report for the USDJPY\_TDS custom symbol. The filename attributes the ticks to Darwinex. The report identifies RannForex-Server build 6410 and displays 99% real ticks. Raw ticks and the symbol import settings were not supplied.
- Source: ForexLAB, as credited in the supplied license · 1.10, source SHA-256 05266f84bb765958fd08c679463c5d191ed9ad5dbaca36c063888c23e2b936a6
- Source license: MIT
- Spread: The tested entry ceiling was 2.0 pips. The underlying bid and ask quotes were not supplied.
- Commission: USD 0.00 across the supplied deals.
- Swap: USD 0.00 across the supplied deals.
- Execution: This report matches the +401.28 USD run that the accompanying notes identify as fixed 200 ms delay. The HTML does not show the delay value. The recorded order deviation input is 10 points.

Parameters and report hashes appear in [metadata.json](metadata.json).

## Backtest results

| Run | Partition | Dates | Tick model | Net profit (USD) | Trades | Profit factor | Max equity drawdown |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: |
| supplied-historical-run | unsplit | 2022-01-01 to 2026-11-12 | real-ticks | 401.28 | 264 | 1.77 | 7.44% |

Net profit and counts are reported by the supplied tester exports. The runs are historical simulations.

## Interpretation supplied with the experiment

The supplied run records 264 closed trades and USD 401.28 in net profit. Commission and swap were both zero in the deal rows. This is a single historical short-only result. It does not establish an effect relative to a matched short-only baseline or a positive result on unseen data.

## Limitations

- The supplied HTML verifies the reported figures, but the test has not been independently rerun.
- The supplied report covers an already reviewed period. No out-of-sample run was supplied.
- All 264 entries were short and occurred before 01&#58;00 UTC under the documented server offset.
- The report models zero commission and swap and is not a live execution record.
- The exact tick data, custom-symbol import settings and separate 10 ms tester report were not supplied.
- The original preset disables demo or live trading. The historical HTML shows the master input enabled.
- No numeric equity series was supplied. Closed deal balance is not equity.

[Research methodology](../../../docs/methodology.md) · [Trading risk](../../../docs/risk.md)

The original MQL5 source is distributed under MIT. See the [original license and copyright notice](source/LICENSE).
