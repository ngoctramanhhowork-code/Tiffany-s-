# Residential Energy Intelligence

**A Python + R analytics proof of concept for an Australian electricity retailer**

How can residential consumption evidence help customer advisers and short-term demand planners make better decisions? This project connects measurement quality, descriptive analysis, statistical inference and chronological forecasting. It is not a live commercial system.

## Decision summary

| Business question | Evidence | Recommended action |
|---|---|---|
| Which customers merit further assessment? | Property 7 averaged 23.07 kWh/day versus Property 4 at 11.36, across 41 matched dates. | Investigate individual consumption patterns; high use does not establish inefficiency. |
| When is consumption typically highest? | Equal-weight household profile peaks at 18:00–19:00 Sydney time (1.224 kWh/household-hour); 18:00–21:00 represents 19.79% of its daily energy. | Prioritise evening monitoring and investigate flexible loads before intervention. |
| Should weekend advice differ? | +0.200 kWh/day (+1.15%); approximate 95% block-bootstrap CI −1.413 to +1.468 kWh/day. | Do not introduce cohort-wide differential advice solely on these data; investigate heterogeneous patterns. |
| Does Ridge add forecasting value? | Test MAE 1.235 vs 1.413 for daily seasonal naive with fallback and 1.254 for historical-hour median. | Retain median as the transparent benchmark; evaluate Ridge as a challenger on new data. |

## Business context and scope

- **Customer Energy Services Manager:** understand consumption profiles and evidence for differentiated advice.
- **Demand Planning Manager:** assess short-term forecasting feasibility and high-demand monitoring requirements.
- **Scope:** nine source properties; six primary properties (3, 4, 6, 7, 8, 9); shared local period 13 May–15 August 2023. Properties 1, 2 and 5 are flagged for measurement-quality concerns, not proven invalid.

## Data and provenance

Sturmberg, B., Australian National University, *Five-minute resolution electricity data from households on the NSW South Coast*, Zenodo record [10.5281/zenodo.13564093](https://doi.org/10.5281/zenodo.13564093). The project uses the first nine property CSVs, not the entire source dataset. See [source documentation](docs/source_readme.md) for acquisition, attribution and publication precautions.

472,292 raw five-minute records → 39,563 hourly rows (39,007 complete) → 22,055 complete primary household-hours across individual monitoring spans. Missing observations are not replaced with zero.

## Analytical workflow and technologies

| Notebook | Language | Responsibility |
|---|---|---|
| [01 Data preparation](notebooks/01_data_preparation.ipynb) | Python, pandas, NumPy | Timezone conversion, quality checks, cohort screening, kW-to-kWh aggregation |
| [02 Consumption and peak analysis](notebooks/02_consumption_and_peak_demand_analysis.ipynb) | Python, pandas, Matplotlib, seaborn | Matched dates and household profiles; cohort sensitivity |
| [03 Weekday vs weekend inference](notebooks/03_weekday_weekend_statistical_analysis.ipynb) | R, dplyr, ggplot2 | Paired weekly estimator, joint moving-block bootstrap and uncertainty |
| [04 Demand forecasting](notebooks/04_residential_electricity_demand_forecasting.ipynb) | Python, scikit-learn | Midnight-issued 24-hour forecasts, chronological refitting, benchmarks and peak diagnostics |

Python and R share the same file contract: `data/processed/hourly_energy.csv`, UTC timestamps, explicit completeness, property identifiers and kWh units. R is executed with IRkernel inside Jupyter/VS Code; RStudio is optional. All charts are produced directly in Python and R.

## Selected visualisations

### Household consumption varies substantially

![Average daily electricity consumption across 41 matched dates](assets/figures/02_matched_daily_consumption.png)

### The average household profile peaks in the evening

![Equal-weight average household profile](assets/figures/02_average_household_profile.png)

The descriptive peak is not a realised coincident aggregate or network peak. On 25 dates complete for all nine properties, peak timing remains at 18:00; its magnitude decreases from 1.209 to 1.058 kWh/household-hour when flagged properties are included.

### Weekend evidence is inconclusive

![R block bootstrap effect and uncertainty](assets/figures/03_weekend_effect_uncertainty.png)

Six households, 63 eligible household-weeks out of 78 across 13 calendar weeks. The three-week sensitivity interval also includes zero (−1.838 to +1.639). This is not evidence of equivalence. The figure is the recorded R output from the submitted notebook; rerunning Notebook 03 exports the publication-resolution replacement.

### Ridge adds modest value over a strong simple benchmark

![Four forecasting models compared on common observed hours](assets/figures/04_model_comparison.png)

| Model | Test MAE (kWh/cohort-hour) |
|---|---:|
| Daily seasonal naive + fallback | 1.413 |
| Weekly seasonal naive + fallback | 1.501 |
| Historical hour median | 1.254 |
| Ridge regression | 1.235 |

Ridge improves MAE by 12.56% over daily seasonal naive but just 1.52% over the validation-selected median. Only 435 of 552 scheduled test hours are observable (78.80%); all 552 offline forecasts are available. Evening-window errors favour Ridge, but only four of 23 test days support daily peak evaluation. On these days, median peak magnitude MAE is 0.849 kWh versus Ridge 1.141; both have 1.75-hour timing MAE. The historical median benchmark was added after inspection of the original holdout, and EDA used the shared period; this is retrospective evidence, not independent confirmation.

## Recommendations and limitations

- Use individual consumption evidence to prioritise further customer assessment, not to infer energy efficiency or savings.
- Retain a general weekday/weekend advisory strategy pending broader evidence and stakeholder-defined decision thresholds.
- Monitor the historical median baseline and assess Ridge on additional unseen origins, realistic telemetry delays and more complete seasonal data.
- The six-household scope, short monitoring period, missing observations and uncertain channel consistency limit generalisation. No weather, tariff, occupancy, grid import, intervention or cost outcomes are inferred. The study does not establish commercial readiness.

## Repository structure

```text
energy-intelligence/
  data/raw/                      # Source files obtained separately
  data/processed/                # Generated hourly data and result CSVs
  notebooks/                     # Four sequential notebooks
  assets/figures/                # Nine charts (two recorded R previews)
  docs/source_readme.md
  docs/methodology.md
  docs/final_audit.md
  requirements.txt
  .gitignore
  README.md
```

## Reproduction

1. Download the nine original property CSVs according to [source documentation](docs/source_readme.md) and place them in `data/raw/`. Keep the original names.
2. From the project root, create a Python 3.12 environment. For Windows PowerShell:

   ```powershell
   py -3.12 -m venv .venv
   .\.venv\Scripts\Activate.ps1
   python -m pip install -r requirements.txt
   ```

   With an existing uv environment, use `uv pip install -r requirements.txt` instead. On macOS/Linux activate with `source .venv/bin/activate`. Install the VS Code Python and Jupyter extensions.
3. Install R (the recorded run used R 4.5.3). From a terminal with the Python environment active, start R, then execute:

   ```r
   install.packages(c("IRkernel", "dplyr", "ggplot2"))
   IRkernel::installspec(user = TRUE, name = "ir",
                        displayname = "R (Energy Intelligence)")
   ```

   If Jupyter is not on R's PATH, launch R from the activated terminal or add the environment's Scripts/bin directory to the R session's PATH before registering. No RStudio requirement. Recorded installation versions were IRkernel 1.3.2, dplyr 1.2.1 and ggplot2 4.0.5; record the installed versions with `sessionInfo()`.
4. Open the repository root in VS Code. Select the Python environment for 01, 02 and 04; select R for 03. Restart and Run All in numerical order. Notebook 01 creates the processed input; 02 and 03 read it; 04 uses only that file. Notebooks 02–04 export charts; 03 and 04 export result tables.
5. Confirm the notebook output counts and refresh README findings if the source or dependencies change. Run 03 to replace its two recorded chart previews with 300-DPI PNGs and generate its three result CSVs, then check that the effect and intervals agree with the recorded values.

**Verification status:** Notebooks 01, 02 and 04 were executed sequentially in independent Python 3.12.16 processes on a regenerated project input, with saved notebook outputs. This was not fresh Jupyter-kernel execution. Notebook 03's original R output is retained; its point estimate and sample counts were independently reconciled, but R was unavailable in the audit environment, so the updated R cells and exact bootstrap run remain to be verified locally. See [final audit](docs/final_audit.md) for the outstanding checks.
