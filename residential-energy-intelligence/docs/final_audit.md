# Final portfolio audit

## Scope and status
Four submitted notebook files were reviewed, including their code, Markdown, kernel metadata and saved outputs. The nine source CSVs available in the audit workspace were used for fresh Python processing. The original locally generated hourly file and the existing local source_readme.md were not supplied; the audit created a new processed file and a provenance document. Original notebooks were preserved. No Power BI, additional notebooks or new statistical/ML model was introduced.

**Status: ready for final local verification before public publication.** The Python pipeline passed sequential execution in fresh independent Python processes, with no runtime errors or warnings on the final run. This is not equivalent to testing fresh Jupyter kernels on the user's Windows setup. R was not available; the saved R output and plots are retained, the point estimate and sample sizes were reconciled separately, and the new R export cells remain unexecuted. Do not describe the entire revised four-notebook project as fully rerun until local verification is complete.

## Material changes
| File | Revision |
|---|---|
| 01 | Validated schema, UTC keys, five-minute alignment, demand quality, component and solar-zero diagnostics, explicit cohort rationale, energy-conservation and expected-count checks. Added directory creation; corrected pandas resample deprecation. All properties retained. |
| 02 | Clarified matched dates, weekly coverage and average-household estimand; dynamic subtitles, consistent palette, 300-DPI exports; removed redundant matched-summary display. |
| 03 | Preserved R, pairing, equal weighting and bootstrap. Explained dependence, discarded draws and non-equivalence; added assertions, chart export and three unrounded CSV export calls plus sessionInfo. |
| 04 | Removed silent reference input fallback; confirmed leakage checks and 24-hour origin alignment; preserved original model and four benchmarks, clarified retrospective evaluation; added figure exports. |
| Repository | Added README, source/methodology documentation, environment instructions, root ignore rules and this audit. Nine figures including two recorded R previews; four forecast CSVs and the regenerated hourly dataset included in the private archive. |

## Evidence reconciliation

| Metric | Result | Audit evidence |
|---|---|---|
| Raw data | 472,292 observations, 9 properties, 2,390 missing intervals | Python rerun |
| Hourly file | 39,563 rows, 39,007 complete; 22,055 primary complete hours | Python rerun |
| Descriptive | 502 complete household-days; 41 matched dates; 74/78 weekly profiles | Python rerun |
| Average household peak | 18:00–19:00, 1.224 kWh/household-hour; 19.79% in 18–21 window | Python rerun |
| Cohort sensitivity | 25 matched dates; peak stays 18:00; 1.209 vs 1.058 kWh | Python rerun |
| R eligibility and point effect | 63/78 household-weeks; weekday 17.366079, weekend 17.565857, difference +0.199778 kWh/day (+1.150392%) | Independent aggregation matched recorded R results |
| R primary absolute/relative 95% CI | [−1.413, 1.468] kWh/day, [−7.654, 8.707]% | Recorded R output, not rerun |
| R sensitivity 95% CI | [−1.838, 1.639] kWh/day | Recorded R output, not rerun |
| Forecast validation | Median MAE 1.333; Ridge 1.320 | Python rerun |
| Forecast test MAE | Daily 1.413; weekly 1.501; median 1.254; Ridge 1.235 | Python rerun |
| Ridge incremental improvement | 12.56% vs daily; 1.52% vs median | Python rerun |
| Test coverage | 435/552 common observed hours, 552/552 offline forecasts | Python rerun |
| Complete daily peak assessment | 4/23 dates; median magnitude MAE 0.849, Ridge 1.141 kWh; both timing MAE 1.75 h | Python rerun |

The results do not alter the original business conclusions: retain general customer advice pending better evidence; assess evening use and individual behaviours; use median as the strong simple forecast benchmark and Ridge as a challenger. No cost savings, causal effect, equivalence or commercial deployment result is claimed.

## Remaining local checks
1. Copy the revised files into a separate project copy (keep local originals). Place source CSVs under data/raw.
2. Check source licence and original source notes before committing data. Raw files are excluded from the archive; household-level processed data are ignored by Git by default.
3. Run all four notebooks with fresh intended kernels in order. Use Python for 01/02/04 and IRkernel for 03. Confirm counts and outputs; check no warnings in your actual installed versions.
4. After running R, confirm the three newly generated CSVs exist in data/processed and both R chart files are 300 DPI. The supplied previews are original 120-DPI PNGs, not new R exports. Confirm 9,998 and 9,993 valid draws and the reported intervals, or update documentation if reproducibly different.
5. Review the README, charts and repository diff; ensure no local paths, raw traces, secrets or virtual environment are committed.

## CV bullets (after local verification)
- Built a reproducible Python–R residential energy analytics pipeline, processing 472k five-minute records and documenting measurement-quality and missing-data checks.
- Applied within-household weekly comparisons and joint moving-block bootstrap to quantify weekday/weekend consumption differences, translating inconclusive evidence into actionable customer advisory recommendations.
- Evaluated leakage-safe 24-hour forecasts against three transparent benchmarks; Ridge reduced observed test MAE by 12.56% versus daily seasonal naive with fallback and 1.52% versus a historical-hour median, with explicit evaluation coverage and peak limitations.

## Technical interview questions
1. Why did you use 41 matched dates for household comparisons but 502 complete household-days for the average profile?
2. How did you distinguish cross-channel measurement concerns from proven meter faults, and why retain Property 6?
3. Why did you resample calendar-week blocks jointly across properties instead of treating 63 household-weeks as independent?
4. How did you prevent leakage in the midnight-issued 24-hour forecasts and handle missing lag values without imputing targets?
5. Why recommend a median benchmark despite Ridge achieving lower overall MAE, and what evidence would justify deployment?
