# ForexLAB DAX Evening Flow v1.51

An MQL5 Expert Advisor for DAX40 H1. The strategy evaluates completed candles for evening long entries using trend extension, tick activity and directional flow. Times are on the broker server clock.

[MQL5 source](source/ForexLAB_DAX_Evening_Flow_v1.51.mq5) · [MIT license for the source](source/LICENSE) · [Presets](settings/) · [Experiment metadata](metadata.json)

## Historical comparison

The figures below were checked against three supplied RannForex MT5 tester reports for the test interval shown in the HTML (2020-01-01 to 2026-11-19). Versions in the table are attributed by the package's research notes. The published v1.51 source compiled successfully and has no reproduced backtest in this publication.

| Candidate | Historical version per notes | Starting deposit | Trades | Net P/L | Profit factor | Maximum equity drawdown¹ |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| C01 | 1.40 | 10 000.00 USD | 556 | 5,966.66 USD | 1.61 | 5.60% |
| Absolute | 1.50 | 10 000.00 EUR | 199 | 2,703.71 EUR | 2.15 | 2.82% |
| H02 | 1.50 | 10 000.00 USD | 473 | 5,649.27 USD | 1.65 | 7.68% |

¹ The percentage attached to the tester's **Equity Drawdown Maximal** monetary measure. The separate maximum relative drawdown field may differ.

The included comparison CSV refers to different test dates and totals, so the table uses the HTML figures. The Absolute run is denominated in EUR. The two USD runs are also listed in metadata.json without currency conversion. The historical comparison has no independent out-of-sample test. H03 is an optimization preset without a reported result. The preserved presets are research inputs. Preset-to-run equivalence has not been independently established.

[Research methodology](../../../docs/methodology.md) · [Trading risk](../../../docs/risk.md)
