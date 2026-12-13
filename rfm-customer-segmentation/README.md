
# RFM Customer Segmentation | SQL Server

**From transaction data to practical customer retention and growth decisions.**  
**Tools:** SQL Server, T-SQL, SSMS | **Dataset:** Global Superstore, 2020–2023 | **Analysis snapshot:** 31 Dec 2023

A retailer has limited time and budget for customer engagement. Sending win-back offers to everyone labelled *At Risk* can waste incentives, while focusing only on top spenders can miss opportunities elsewhere. I used RFM analysis, purchasing cadence and reported profit to identify **who merits a closer look, what action is worth testing, and how reliable the targeting rules are**.

| At a glance | Result |
|---|---:|
| Eligible order lines | **48,247** |
| Inferred analytical customer profiles | **795** |
| Historical sales analysed | **$11.82M** |
| High-sales profiles in attention segments | **53** |
| Priority reactivation candidates for review | **14** |
| Engaged, profitable profiles to consider for development tests | **122** |

> **Bottom line:** Investigate a small, evidence-backed retention audience while testing customer development beyond the VIP tier. These are **proposed experiments**, not campaigns conducted or revenue uplift achieved.

## Business questions

1. **Who is engaged, and who creates value?** How do recency, purchase frequency, sales and profit differ across customer groups?
2. **Where should retention efforts start?** Which historically valuable customers show unusual inactivity relative to their own purchasing pattern?
3. **Where can customer value grow beyond retention?** Which engaged customers outside the top-spender tier are worth testing for repeat purchases or cross-sell?
4. **How reliable are these decisions?** Do return matching, customer identity and RFM scoring assumptions change the recommendations?

## Data and method

| Source | Records | Role in the analysis |
|---|---:|---|
| [`Orders_Full.csv`](data/Orders_Full.csv) | 51,290 order lines | Purchases, dates, sales, profit and discounts |
| [`Return_Full.csv`](data/Return_Full.csv) | 1,173 return records | Identify returned order references |
| [`segment scores.csv`](data/segment%20scores.csv) | 128 source mappings | Map three-digit RFM codes to 11 customer segments; conflicting mappings were resolved during preparation |

**Data preparation.** I checked row uniqueness and missing values, preserved **14 invalid shipping dates** as missing, and investigated return matches before excluding transactions. The audit identified **2,935 lines with unique return keys**, **108 lines with return keys shared by multiple customers**, and **7 cross-market collisions** that an order-ID-only rule would exclude incorrectly. The main analysis excludes 3,043 composite-matched lines, leaving **48,247 eligible order lines**.

The source has **1,590 raw customer IDs**. A consistent ID-and-name pattern allowed them to be grouped into **795 inferred analytical profiles**; this grouping is a documented assumption, **not verified real-world identity**.

<details>
<summary>View SQL evidence — return matching and identity checks</summary>

![Return classification and customer identity validation](screenshots/01_return_reconciliation.png)

</details>

**RFM definitions (as of 31 Dec 2023):**

| Measure | Calculation | Better when |
|---|---|---|
| **Recency (R)** | Days since the last eligible purchase | Lower |
| **Frequency (F)** | Number of **distinct purchase dates** during 2020–2023 | Higher |
| **Monetary (M)** | Total eligible historical sales | Higher |

I assigned scores **1–5 (5 = best)** using `PERCENTILE_DISC` cutoffs at the 20th, 40th, 60th and 80th percentiles, then mapped the resulting RFM codes to **11 segments**. Unlike row-based `NTILE(5)`, this scoring rule does not separate customers with identical values of the same metric into different scores. Profit and purchase-gap indicators were used **after** RFM scoring to evaluate business actions, not to redefine RFM.

## Findings and business decisions

### Q1. Engagement and customer value tell different stories

| Segment | Profiles | Avg. recency (days) | Avg. purchase days | Avg. sales/profile |
|---|---:|---:|---:|---:|
| Champions | 69 | 5.4 | 36.7 | $21,673 |
| Loyal | 69 | 13.8 | 34.7 | $19,039 |
| At Risk | 116 | 41.2 | 32.8 | $17,422 |
| Cannot Lose Them | 38 | 60.3 | 30.7 | $18,778 |

*Cannot Lose Them* customers bought on roughly **31 distinct days** and spent **$18.8K per profile** on average, yet their last purchase was about **60 days** before the snapshot versus **5 days** for Champions. Their past purchasing value remains meaningful; the question is whether their recent inactivity is unusual **for their own purchase cycle**. *At Risk* holds the largest historical sales pool (**$2.02M; 17.09%**), but its label is **not a measured churn probability**.

**Decision:** Protect active Champions and Loyal customers through service quality and relevant recommendations—not blanket discounts. For previously valuable but less-recent profiles, check individual purchasing cadence before considering a reactivation offer.

### Q2. Retention should start with a testable shortlist, not an entire segment

I first identified **53 top-20%-by-sales profiles** in *At Risk*, *Cannot Lose Them* or *Need Attention*. To narrow the audience, I checked whether time since purchase was at least **twice the customer's median gap between purchase dates**, and whether the customer had **positive reported historical profit**.

| High-sales attention segment | Profiles | Meet additional criteria (P1) | P1 share |
|---|---:|---:|---:|
| At Risk | 34 | 7 | 20.6% |
| Cannot Lose Them | 14 | 7 | **50.0%** |
| Need Attention | 5 | 0 | 0.0% |
| **Total** | **53** | **14** | **26.4%** |

The **14 P1 profiles** represent **$316,136 in historical sales** and **$42,890 in reported profit**. The other **39 profiles** remain a review/monitor group, including five with non-positive reported profit. Although At Risk contains the bigger high-sales pool, *Cannot Lose Them* has the higher concentration of additional inactivity signals (**50% vs 20.6%**).

**Decision:** Review these 14 profiles first for current activity, contact permission, customer needs and likely margin. Test low-cost, relevant outreach before considering discounts. Monitor P2 rather than automatically targeting all 53 customers.

**How to measure it:** Track reactivation and repeat purchases, but make a rollout decision using **incremental contribution after campaign and discount costs**, ideally against a comparable holdout. With just 14 profiles, the first exercise is best treated as an **operational feasibility pilot**, not a statistically convincing uplift experiment.

### Q3. Growth opportunities extend beyond the highest spenders

The top **20% of profiles generated 30.32%** of historical sales; the remaining **80% generated 69.68%**. Top spenders matter, but a VIP-only strategy would overlook most existing sales activity.

To explore development opportunities, I screened customers **outside the top 20% by sales** who belonged to *Potential Loyalist* or *Promising*, had **R score ≥ 4**, and generated **positive reported profit**:

| Development cohort | Profiles | Historical sales | Reported profit | Avg. purchase days | Avg. recency |
|---|---:|---:|---:|---:|---:|
| Potential Loyalist | 74 | $927,098 | $109,846 | 32.6 | 5.6 days |
| Promising | 48 | $675,534 | $86,752 | 26.8 | 4.4 days |
| **Total** | **122** | **$1.60M** | **$196,598** | — | — |

*Potential Loyalist* customers bought on **more distinct days** but spent **less per profile** than Promising customers (**$12.5K vs $14.1K**). This makes **basket expansion or complementary-product suggestions** a reasonable hypothesis to investigate—subject to product-affinity checks. *Promising* customers purchased more recently but on fewer days, making **next-purchase reminders or repeat-purchase journeys** worth testing.

**Decision:** Run **different lifecycle experiments** for the two cohorts, rather than sending a generic promotion. Compare incremental purchase frequency, sales per customer and **contribution margin after costs** with suitable controls. Their **$1.60M is historical sales, not projected growth**.

<details>
<summary>View supporting SQL output — historical sales concentration</summary>

![Top 10%, next 10% and remaining 80% of customers](screenshots/03_customer_value_tier.png)

</details>

### Q4. Targeting remains useful, but data assumptions change some decisions

I recalculated RFM and the target lists under alternative return rules, then compared the results with the percentile baseline.

| Check | Observed result | What it means |
|---|---|---|
| Return matching by `Order_ID` only | **0** segment changes; **53/53** attention profiles retained | Minimal impact on this audience |
| Retain ambiguous multi-customer return keys | **28/795** segment changes; **51/53** attention profiles retained | Some targeting movement warrants review |
| P1 membership under alternative return rules | **14/14** P1 profiles still belong to high-sales attention segments with positive profit | Encouraging membership stability, **not** a rechecked purchase-gap signal |
| Percentile vs legacy `NTILE(5)` | **116/795** segment changes; **0** tied values split across R/F/M scores in percentile snapshot | Scoring choice materially changes labels |
| Identity grouping | **1,590 raw IDs vs 795 inferred profiles**; sales totals reconcile | Customer identity assumptions change segment composition |

**Decision:** Version the matching and scoring rules, investigate ambiguous returns and validate the live audience before sending campaigns. The P1 stability test **holds baseline purchase-gap signals fixed**; it does not recalculate purchase cadence for every alternative scenario. Robustness is **not proof of predictive accuracy**.

## What I would do next

| Priority | Practical next step | Success measure |
|---|---|---|
| **Recover** | Refresh activity and check contact eligibility; test relevant reactivation for selected P1 profiles | Incremental repeat purchases and contribution after costs |
| **Develop** | Test category-relevant cross-sell for Potential Loyalist and repeat-purchase journeys for Promising | Incremental purchase frequency, order value and contribution margin |
| **Protect** | Maintain service quality for Champions and Loyal; avoid unnecessary discounts | Retention, repeat purchases and profitability versus a comparator |

Before scaling, I would confirm product affinity, customer contact permissions, unit economics and a sufficiently large evaluation sample. **No campaigns were executed in this project.**

## SQL workflow

| Script | Purpose |
|---|---|
| [`01_Data_Preparation.sql`](sql/01_Data_Preparation.sql) | Data-quality validation, return-key checks and inferred customer identity |
| [`02_RFM_Segmentation.sql`](sql/02_RFM_Segmentation.sql) | RFM calculation, tie-consistent percentile scoring and versioned snapshot |
| [`03_Business_Analysis.sql`](sql/03_Business_Analysis.sql) | Engagement, profitability, retention priorities and growth cohorts |
| [`04_Robustness_Checks_Optimized.sql`](sql/04_Robustness_Checks_Optimized.sql) | Return, identity and scoring sensitivity; stability of target membership |

**To reproduce:** Import the CSV files into `[SQL RFM 1]`, then run scripts **01 → 02 → 03 → 04** in SQL Server Management Studio. The scripts include validation queries; scripts 03 and 04 use temporary tables. The revised percentile snapshot is kept separate from the legacy NTILE snapshot.

## Limitations

This is a **historical analysis at 31 Dec 2023**, not a live campaign-ready customer list. Customer identity was inferred from a sample-data pattern rather than independently verified. Return records do not identify exact refunded line items or refund timing. The **median-gap ratio ≥ 2** is a screening heuristic, not a validated churn model. `Profit` is a reported historical field, not incremental campaign profit. Percentile scores are relative to this dataset and may shift as the customer mix changes. No control-group experiments, uplift measurements or forward-looking predictions were performed.

**Takeaway:** The value of RFM is not the label itself. It is a transparent way to move from imperfect transactions to **who merits investigation, which intervention to test, and what evidence would justify investing further**.
