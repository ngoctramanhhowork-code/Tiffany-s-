
# RFM Customer Segmentation | SQL Server

**Global retail customer analysis · T-SQL · 2020–2023**  
**Analysis snapshot:** 31 December 2023

**Which customers should a retailer prioritize—and how much confidence can we place in the segments used to target them?**

I analyzed **51,290 retail order lines** using Recency, Frequency and Monetary (RFM) scoring, then tested how customer identity, return attribution and scoring choices affect the outcome. The final baseline contains **795 inferred customer profiles**, **11 segments** and **$11.82M in retained historical sales**. Beyond identifying valuable customers, the project asks whether those classifications are reliable enough to guide retention campaigns.

## Business questions

A retailer cannot give every customer the same attention or marketing budget. This analysis addresses four practical questions:

1. **Who are the most engaged and valuable customers?** How do purchasing recency, frequency and spend differ across the customer base?
2. **Where should retention efforts start?** Which historically valuable customers also show signs of reduced engagement?
3. **Does an 80/20 approach fit this business?** How concentrated is historical sales value?
4. **Can we trust the targeting list?** Would alternative data-cleaning or RFM-scoring assumptions change customer segments?

| RFM measure | Business meaning | Calculated as | Better when |
|---|---|---|---|
| **Recency** | How recently did they buy? | Days since last eligible purchase as of 31 Dec 2023 | Lower |
| **Frequency** | How often do they buy? | Number of **distinct purchase dates** | Higher |
| **Monetary** | How much have they spent? | Total historical `Sales` from eligible lines | Higher |

Each measure is scored from 1 to 5 using `NTILE(5)` (**5 = better**); the combined three-digit RFM code is mapped to one of 11 customer segments.

## Dataset & tools

**Dataset:** Global Superstore sample retail orders (2020–2023, seven markets). Sales values are treated as USD as supplied.

| Source file | Rows | Purpose |
|---|---:|---|
| [`Orders_Full.csv`](data/Orders_Full.csv) | 51,290 | Product-line order history |
| [`Return_Full.csv`](data/Return_Full.csv) | 1,173 | Returned order references |
| [`segment scores.csv`](data/segment%20scores.csv) | 128 | RFM-code-to-segment lookup |

**Tools:** Microsoft SQL Server, SQL Server Management Studio (SSMS), T-SQL. Core techniques include `TRY_CONVERT`, CTEs, `EXISTS`, `COUNT(DISTINCT)`, `NTILE`, `ROW_NUMBER`, `LAG`, `PERCENTILE_CONT` and `CUME_DIST`—used where they answer a specific data or business question.

## Approach: from source data to actionable segments

```text
51,290 source order lines + returns + segment lookup
           |
           v
   Validate data and return keys
           |
           v
48,247 eligible order lines ($11.82M historical sales)
           |
           v
Resolve 1,590 raw Customer_IDs into 795 inferred customer profiles
           |
           v
Calculate R, F and M -> score with NTILE(5) -> map 11 segments
           |
           +--> Customer value and purchase-cadence analysis
           +--> Return, customer-identity and scoring sensitivity tests
```

### Data decisions that mattered

- **Return attribution.** Matching solely on `Order_ID` would remove **7 extra lines** whose order IDs appear in different markets. The baseline uses **Order ID + normalized Market**; it excludes **3,043 matched lines**, including **108 lines linked to return keys shared by multiple customers**. Because returns are not item-level, this is an explicit assumption rather than a verified product-level refund calculation.
- **Customer identity.** The dataset has **1,590 raw customer IDs** but **795 customer names** with a consistent pairing pattern. I created and validated a dataset-specific identity map, then recomputed purchase-day frequency at the merged customer level. The merged identities remain **inferred**, not independently verified.
- **Data integrity.** I preserved and flagged **14 invalid shipping dates** instead of inventing replacements; RFM relies on the valid `Order_Date`. I also resolved conflicting labels for three RFM codes (`231`, `241`, `251`) so the segment lookup does not duplicate customers.

![Return matching and customer identity checks](screenshots/01_return_reconciliation.png)

**Baseline reconciliation:** 51,290 source lines → **48,247 eligible lines** → **795 profiles**, with **$11,824,457.77** in historical retained sales.

## Key findings

### 1. At Risk holds the largest historical revenue pool—not necessarily the highest churn probability

| Segment | Customers | Historical sales | Sales share |
|---|---:|---:|---:|
| **At Risk** | **133** | **$2.28M** | **19.26%** |
| Champions | 79 | $1.70M | 14.39% |
| Potential Loyalist | 113 | $1.42M | 12.05% |
| Loyal | 72 | $1.34M | 11.35% |

The **At Risk** segment contributes more historical sales than any other group. This makes it a sensible place to investigate retention opportunities, but RFM labels are **descriptive**, not churn probabilities. Champions and Loyal need a different strategy: preserve strong relationships without unnecessarily discounting purchases that would have happened anyway.

![Sales contribution across 11 RFM segments](screenshots/02_segment_performance.png)

### 2. The top 20% account for only 30.32% of historical sales

The highest-spending **159 of 795 profiles** contribute **30.32%** of sales, not 80%. A VIP-only marketing strategy would overlook a large share of the customer base.

![Historical revenue concentration by customer value tier](screenshots/03_customer_value_tier.png)

More importantly, **56 top-20%-value profiles** fall into **At Risk (38), Cannot Lose Them (12), or Need Attention (6)**. Together they represent approximately **$1.25M in historical sales**—a focused audience for a reactivation experiment, **not** $1.25M of proven future revenue at risk.

![High-value customers within RFM segments](screenshots/04_value_segment_matrix.png)

### 3. Purchasing rhythm helps distinguish different forms of inactivity

Using `LAG()` across distinct purchase dates, I compared days since last purchase with each customer's typical historical gap. A **recency-to-gap ratio ≥ 2** flags a current interval at least twice as long as the customer's estimated normal interval.

| Gap reference | Customers flagged |
|---|---:|
| Average purchase gap | **26** |
| Median purchase gap | **65** |
| Flagged by both | **26** |

The **39 median-only flags** show that the choice of baseline changes whom we would contact. For example, **27.8%** of Cannot Lose Them customers exceed the average-gap threshold, versus **3.0%** of At Risk customers. This adds useful context to RFM—but the threshold is an exploratory signal, **not a validated churn predictor**.

![Purchase-gap analysis and average-versus-median sensitivity](screenshots/05_gap_robustness.png)

## Robustness: do the conclusions survive different assumptions?

I recalculated RFM under alternative assumptions instead of accepting the baseline ranking at face value.

| Test | Observed effect | Why it matters |
|---|---|---|
| Match returns by `Order_ID` only | **0 of 795** changed segments | Segment labels stayed stable, but 7 extra order lines were removed |
| Keep ambiguous multi-customer return lines | **24 of 795 (3.02%)** changed segments | Return attribution matters for individual targeting |
| Use tie-preserving `CUME_DIST` thresholds instead of `NTILE(5)` | **33 of 795 (4.15%)** changed segments | Ranking boundaries can change segment assignments |
| Use 1,590 raw IDs instead of 795 inferred customer profiles | Segment distributions change materially; aggregate sales reconcile | Customer identity changes the unit of analysis |

Of the **24 return-related segment changes**, **13 occurred without changes to the customer's own R, F or M values**: those profiles moved because relative `NTILE` boundaries shifted when other customers' data changed.

![Sensitivity to alternative return matching rules](screenshots/06_return_sensitivity.png)

![Sensitivity to NTILE versus tie-preserving scoring](screenshots/07_scoring_sensitivity.png)

**Interpretation:** Most assignments were stable under the **specific tests performed**. This is evidence of classification robustness, **not** proof of predictive accuracy or independent verification of customer identities.

## Business recommendations

| Priority | Who to target | Recommended test | Primary KPI |
|---|---|---|---|
| **Recover** | High-value At Risk, Cannot Lose Them, Need Attention | Personalized reactivation with a randomized holdout | **Incremental repeat purchase and margin after campaign costs** |
| **Protect** | Champions and Loyal | Loyalty/service benefits before broad discounting | Repeat purchase retention and incremental margin |
| **Develop** | Potential Loyalist and Promising | Relevant recommendations and next-purchase nudges | Incremental purchase days and contribution margin |

**Where I would start:** Pilot a small reactivation program for the **56 high-value profiles** identified above, prioritizing those with unusual purchase gaps for further investigation. Compare the treatment group with a holdout before scaling. This separates an interesting targeting hypothesis from demonstrated commercial impact.

## SQL workflow & reproducibility

Run the four scripts **in order** in SQL Server 2022+ / SSMS. Each script is intended to run in full within one query window.

| Script | Responsibility |
|---|---|
| [`01_Data_Preparation.sql`](sql/01_Data_Preparation.sql) | Data validation, cleaning, returned-order matching and customer identity mapping |
| [`02_RFM_Segmentation.sql`](sql/02_RFM_Segmentation.sql) | Customer RFM snapshot, quintile scoring and segment mapping |
| [`03_Business_Analysis.sql`](sql/03_Business_Analysis.sql) | Revenue concentration, value-by-segment and purchase rhythm |
| [`04_Robustness_Checks_Optimized.sql`](sql/04_Robustness_Checks_Optimized.sql) | Alternative return/identity/scoring scenarios; temporary tables only |

1. Create database `[SQL RFM 1]` and import the CSVs into `dbo.Orders_Full_Staging`, `dbo.Return_Full` and `dbo.segment_scores` (ensure source text fields are wide enough to prevent truncation).
2. Run `01_Data_Preparation.sql`, followed by `02_RFM_Segmentation.sql`.
3. Run `03_Business_Analysis.sql` and `04_Robustness_Checks_Optimized.sql` to reproduce the business findings and sensitivity results. The fourth script uses a faster default validation mode and does not modify permanent tables.

**Expected baseline:** 51,290 clean lines · 48,247 eligible lines · 795 customer profiles · 11 segments · 0 unmapped profiles · $11,824,457.7705 historical sales. Existing validated snapshots are not silently overwritten.

## Limitations

This project uses sample data and a **single 31 Dec 2023 snapshot**. The two-ID customer mapping is inferred, returns lack item-level attribution and return dates, and `NTILE(5)` may split tied values. Purchase-rhythm thresholds were not tested against future purchases. **Historical sales are not profit, customer lifetime value or forecast revenue loss**. Retention recommendations require controlled testing before being treated as effective.

---

**Takeaway:** RFM provides a useful starting point for marketing decisions. The harder—and more valuable—work is checking the assumptions behind the score, recognizing where classifications can shift, and converting the findings into measurable experiments.
