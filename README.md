# EA ForexLab Open Research

This repository is the research archive for EA ForexLab's open-source Forex Expert Advisor project. It organizes reproducible MQL4 and MQL5 experiments for MetaTrader 4 and MetaTrader 5. The [research catalog](catalog/README.md) lists published experiments alongside the research protocol and submission tools.

An experiment identifies its strategy hypothesis, versions, symbols, dates, inputs, data source, tick modelling and costs. MT5 backtests distinguish real-tick modelling from simulated ticks. Where the design permits, they report out-of-sample tests alongside the development period and show relevant sensitivity to costs or parameters.

| Start here | What it covers |
| --- | --- |
| [Research methodology](docs/methodology.md) | Test design, reporting and evidence standards |
| [Experiment publication template](docs/experiment-template.md) | What to document with each experiment |
| [Metadata schema](schemas/experiment.schema.json) | Machine-readable experiment records |
| [Contributing](CONTRIBUTING.md) | Submission, review and licensing |
| [Security](SECURITY.md) | Reporting vulnerabilities and accidental disclosure |
| [Risk disclaimer](docs/risk.md) | Scope and limitations of the research |

Visit the [EA ForexLab GitHub profile](https://github.com/ea-forexlab) or [official website](https://ea-forexlab.com/?utm_source=github&utm_medium=referral&utm_campaign=open_research&utm_content=research_readme). For the related service, see [ForexLAB Rebate](https://rebate.ea-forexlab.com/?utm_source=github&utm_medium=referral&utm_campaign=open_research&utm_content=research_rebate).

Licenses apply to the materials identified in each experiment. The [TokyoFix source](experiments/market-anomalies/tokyo-fix-usdjpy-h1-darwinex-2022-2026/source/LICENSE) carries the original MIT notice.
