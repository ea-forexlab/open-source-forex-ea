# Experiment publication template

- **Identity** – Experiment ID, title, authors, category, source revision and related EA ForexLab article.
- **Hypothesis** – Trading logic, baseline and criterion for evaluating the hypothesis.
- **Environment** – MT4 or MT5 build, symbol, timeframe, time zone and data source. Identify the tick model for each run.
- **Inputs and costs** – Parameters, configuration hashes, currency, spread, commission, swaps and execution assumptions.
- **Run boundaries** – Start and end dates and inclusion convention. Label in-sample, out-of-sample, sensitivity and replication runs. State any overlap and the rationale.
- **Evidence** – Report identifier and hash, net profit with currency, number of trades and other metrics when supplied. Link to approved charts and summarize missing or conflicting evidence.
- **Conclusions** – What the evidence supports, limitations, alternative explanations, and reproducibility notes. Distinguish hypothesized performance from measured historical results.
- **Rights** – Source owner, redistribution terms, data provenance, publication approval and approved paths.

Use the [metadata schema](../schemas/experiment.schema.json) for the accompanying record and read the [risk disclaimer](risk.md).
