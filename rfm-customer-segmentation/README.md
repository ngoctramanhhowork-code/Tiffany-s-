# RFM Customer Segmentation | SQL Server

**Turning retail transaction history into clearer retention and growth decisions.**  
**Tools:** SQL Server, T-SQL, SSMS · **Dataset:** Global Superstore (2020–2023) · **Analysis date:** 31 Dec 2023

A retailer should not offer the same incentive to every customer who appears inactive—or spend its entire marketing budget on its biggest buyers. I used RFM segmentation, purchase cadence and reported profit to separate **customers worth investigating for reactivation** from **engaged customers worth developing**, then tested how sensitive those choices were to data and scoring assumptions.

| Analysis at a glance | Result |
|---|---:|
| Eligible order lines / inferred customer profiles | **48,247 / 795** |
| Historical sales after return-matching exclusions | **$11.82M** |
| High-sales profiles in attention segments | **53** |
| Retention candidates to investigate first | **14** |
| Engaged, profitable profiles outside the top 20% by sales | **122** |

> **The key decision:** Start with a small, evidence-backed reactivation review while testing customer development beyond the VIP tier. These are proposed actions, **not campaigns executed or revenue uplift achieved**.

## Business questions

1. **Who is engaged, and who creates value?** How do purchase recency, frequency, spend and reported profit differ?
2. **Where should retention start?** Which previously valuable profiles show more unusual inactivity than their own purchase history suggests?
3. **Where can customer value grow beyond retention?** Which active, profitable customers might respond to stronger repeat-purchase or cross-sell journeys?
4. **How reliable are these choices?** Do return attribution, customer identity and scoring rules materially change who gets targeted?

## Data and analytical approach

The source comprises **51,290 product-line order records**, **1,173 return records** and an RFM-to-segment lookup. Dates span 2020–2023; amounts are reported in USD. The analysis uses `Orders_Full`, `Return_Full` and `segment_scores` (see the [`data/`](data/) folder).

Before scoring, I checked import quality and preserved **14 invalid shipping dates** as missing rather than inventing replacements. Return matching identified **2,935 unique-key matched order lines**, **108 ambiguous multi-customer matched lines**, and **7 cross-market collisions** that an order-ID-only match would mishandle. I retained **48,247 eligible order lines** for the main analysis. The source's **1,590 customer IDs were paired into 795 analytical profiles** based on a consistent sample-data pattern; this is an *inferred identity*, not verified customer identity.

![Return matching and customer-identity checks](screenshots/01_return_reconciliation.png)

For each analytical profile, I calculated:

| RFM measure | Definition | Better when |
|---|---|---|
| **Recency** | Days since the most recent purchase, measured at **31 Dec 2023** | Lower |
| **Frequency** | Number of **distinct purchase dates** in the analysis window | Higher |
| **Monetary** | Sum of eligible historical line sales | Higher |

I used `PERCENTILE_DISC` cutoffs at 20%, 40%, 60% and 80% to assign R, F and M scores from **1 to 5 (best)**, then mapped the resulting three-digit codes to **11 segments**. This keeps identical metric values at the same score, unlike row-based quintiles that can split ties. Reported profit and each customer's median time between purchase dates were added for business prioritisation; neither changes the definition of the RFM scores.

## Findings and business decisions

### Q1. Engagement and customer value do not always move together

| Segment | Profiles | Avg. recency (days) | Avg. purchase days | Avg. sales/profile |
|---|---:|---:|---:|---:|
| Champions | 69 | 5.4 | 36.7 | $21,673 |
| Loyal | 69 | 13.8 | 34.7 | $19,039 |
| At Risk | 116 | 41.2 | 32.8 | $17,422 |
| Cannot Lose Them | 38 | 60.3 | 30.7 | $18,778 |

*Cannot Lose Them* customers purchased on roughly **31 distinct days** on average and generated nearly **$18.8K** historical sales per profile—yet their last purchase was, on average, **60 days** before the snapshot versus **5 days** for Champions. Their past value is relatively strong; the immediate question is whether the longer gap is unusual for *their* purchase cycle. Meanwhile, **At Risk is the largest segment by historical sales ($2.02M, 17.09%)**, not necessarily the segment with the highest future churn probability.

**Business decision:** Maintain Champions and Loyal customers through reliable service and relevant recommendations rather than automatic discounts. Investigate formerly valuable but less-recent customers using their own purchasing cadence before suggesting a win-back offer.

![Historical sales share by percentile-based RFM segment](screenshots/02_segment_performance_percentile.png)

### Q2. Retention should start with 14 candidates—not everyone labelled “At Risk”

First, I intersected the **top 20% by historical sales** with *At Risk*, *Cannot Lose Them* and *Need Attention*: **53 profiles** representing **$1.18M** in historical sales. I then required a recency-to-**median purchase-gap ratio of at least 2**, plus **positive reported customer-level profit**.

| Retention tier | Profiles | Historical sales | Proposed treatment |
|---|---:|---:|---|
| **P1 — Investigate first** | **14** (7 At Risk, 7 Cannot Lose Them) | **$316,136** | Validate contactability and current needs; consider a low-cost, personalised reactivation pilot |
| **P2 — Review / monitor** | **39** | **$860,871** | Investigate normal buying cycles and margins; do not send blanket incentives |

The **14 P1 profiles** also generated **$42,890 in reported historical profit**. Importantly, **7 of 14 high-sales Cannot Lose Them** profiles qualify, versus **7 of 34 high-sales At Risk** profiles. This makes the former a more concentrated place to *investigate* unusual inactivity, despite At Risk having the larger sales pool. **Five P2 profiles have non-positive reported profit**, another reason not to equate sales rank with marketing value.

**Business decision:** Review P1 for product relevance, up-to-date activity, marketing consent and expected margin. Start with reminders or recommendations; use discounts only where economically justified. Evaluate **incremental repeat purchases and incremental contribution after campaign costs**, ideally against an appropriate control group. A 14-profile pilot may test operational feasibility, but is **too small on its own to establish reliable causal uplift**.

![Retention shortlist: high-sales attention profiles versus first-review candidates](screenshots/04_retention_priorities_percentile.png)

### Q3. There is a credible customer-development opportunity outside the VIP tier

The top **20%** of profiles account for **30.32%** of historical sales—not the conventional 80%. The remaining **80% contribute 69.68%**, so focusing exclusively on VIP customers would overlook most existing sales activity.

To find a more specific growth hypothesis, I screened **non-top-20% customers** in *Potential Loyalist* and *Promising* with **R score ≥ 4** and **positive reported profit**:

| Development cohort | Profiles | Historical sales | Reported profit | Avg. purchase days | Avg. recency |
|---|---:|---:|---:|---:|---:|
| Potential Loyalist | **74** | **$927,098** | **$109,846** | 32.6 | 5.6 days |
| Promising | **48** | **$675,534** | **$86,752** | 26.8 | 4.4 days |
| **Total** | **122** | **$1.60M** | **$196,598** | — | — |

*Potential Loyalist* profiles bought on more distinct days but spent less on average per profile (**$12.5K versus $14.1K**). This suggests testing **relevant complementary products or basket expansion**—after checking product affinity, not assuming it. *Promising* profiles purchased more recently but on fewer distinct days, making **next-purchase reminders or a second-purchase journey** plausible tests.

**Business decision:** Run separate, small lifecycle experiments rather than applying a universal promotion. Compare **incremental purchase frequency, order value and contribution margin** with a relevant holdout. The $1.60M is *historical sales represented by this cohort*, **not forecast growth**.

![Sales concentration across customer value tiers](screenshots/03_customer_value_tier.png)

### Q4. The targeting logic is useful, but its assumptions matter

I recalculated RFM under alternative return-matching rules and compared the resulting targeting lists with the percentile baseline.

| Robustness check | Observed result | Decision implication |
|---|---|---|
| Return match by `Order_ID` only | **0** segment changes; **53/53** attention targets retained | Little change to this target pool |
| Keep ambiguous multi-customer return keys | **28/795** segment changes; **51/53** attention targets retained | Some segment and targeting movement; review ambiguous matches |
| Retention candidate stability | **14/14** baseline P1 profiles remain in the high-sales attention pool with positive profit in both return scenarios | Encouraging stability of *target membership*, not a revalidated gap signal |
| Percentile vs legacy `NTILE(5)` | **116/795** changed segments; **0** split tied R/F/M values in the percentile snapshot | The scoring rule materially affects labels; document and version it |
| Raw IDs vs inferred customer profiles | **1,590 vs 795** profiles; historical sales reconcile | Identity assumptions affect segmentation, even with unchanged total sales |

**Business decision:** Keep the rules versioned and make the eligibility checks repeatable before each campaign. The robustness test holds **baseline purchase-gap signals fixed**; it does **not** recompute every customer's purchase rhythm under each alternative return scenario. Nor does label stability establish predictive accuracy.

## Recommended next steps

1. **Operationalise with current data:** Refresh orders and returns, verify customer identity and permission to contact, and review recent category and price behaviour. The 2023 snapshot is a historical case study, not a current send list.
2. **Test two different interventions:** A cost-controlled reactivation feasibility test for P1; separate cross-sell / repeat-purchase experiments for the 122 development candidates, subject to current eligibility.
3. **Scale on incremental economics:** Compare treated and untreated customers, including contact costs, discount costs and reported profit; expand only after sufficient sample and observation time support a decision.

## SQL files and reproducibility

| Script | Purpose |
|---|---|
| [`01_Data_Preparation.sql`](sql/01_Data_Preparation.sql) | Validate source data, audit returns and infer analytical customer identities |
| [`02_RFM_Segmentation.sql`](sql/02_RFM_Segmentation.sql) | Calculate RFM, apply tie-consistent percentile scoring and store a versioned snapshot |
| [`03_Business_Analysis.sql`](sql/03_Business_Analysis.sql) | Compare customer behaviour, build retention priorities and explore customer-development candidates |
| [`04_Robustness_Checks.sql`](sql/04_Robustness_Checks.sql) | Test return, identity and scoring sensitivity, including stability of targeting membership |

**Run order:** Import the source CSVs into database `[SQL RFM 1]`, then execute scripts **01 → 02 → 03 → 04** in SQL Server / SSMS. Scripts 03–04 use temporary tables for analysis; 02 writes a **separate percentile snapshot** so the legacy NTILE snapshot is preserved. The SQL scripts contain the detailed assumptions and validation queries.

## Limitations

The customer mapping is inferred from a sample-data ID pattern, not verified identity; profiles may appear across multiple countries. Returns identify order references, not exact returned line items or refund timing. Purchase-gap ≥ 2 is a **screening heuristic**, not a churn-probability estimate. Reported `Profit` is historical accounting data, not incremental campaign profit. Scoring cutoffs are dataset-relative and the single **31 Dec 2023** snapshot does not establish future behaviour or seasonal patterns. No interventions or controlled experiments were conducted.

**Takeaway:** The value of this analysis is not a segmentation label by itself. It is a traceable path from imperfect transactions to **who to investigate, what to test, and what evidence would justify investing further**.
