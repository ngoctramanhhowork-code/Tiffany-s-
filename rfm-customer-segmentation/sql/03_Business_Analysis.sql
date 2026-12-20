/*
03_Business_Analysis.sql | SQL Server 2022+ | [SQL RFM 1]

BUSINESS QUESTIONS
Q1. Who is engaged and who has historically created customer value?
Q2. Which historically valuable profiles merit retention investigation first?
Q3. Which engaged profiles outside the top-spender tier are plausible candidates
    for experiments to grow purchase frequency or basket value?

INPUTS: dbo.Customer_RFM_Final_Pct, dbo.New_Orders,
        dbo.Customer_Identity_Map (files 01 and 02).
OUTPUTS: Read-only result sets for segment behaviour, revenue concentration,
         growth candidates, purchase rhythm and retention priorities.

INTERPRETATION BOUNDARIES
- Historical sales and source-reported profit are NOT predicted incremental gain.
- Frequency counts distinct purchase days; a purchase-gap ratio of >=2 is an
  exploratory screening rule, NOT a validated churn model.
- Top-20% sales selection is relative to this 795-profile dataset.
- Growth/retention audiences still require live activity, contact eligibility,
  margin review and measured experiments before campaigns are scaled.
- The script creates temporary tables only; run the whole file in one session.
*/
USE [SQL RFM 1];
GO
SET NOCOUNT ON;
-- Require the finalized percentile-scored customer view and the same
-- eligible transaction population; otherwise segment metrics and profitability
-- could be computed under inconsistent preparation rules.
IF OBJECT_ID('dbo.Customer_RFM_Final_Pct','V') IS NULL OR
   OBJECT_ID('dbo.New_Orders','V') IS NULL OR
   OBJECT_ID('dbo.Customer_Identity_Map','V') IS NULL
    THROW 53201,'Run 01 and the revised 02 first.',1;

-- Read eligible transactions once, then calculate purchase-day rhythm once.
-- Reuse the validated order population rather than joining raw imports.
-- Holding transaction grain fixed prevents false profit and frequency totals.
DROP TABLE IF EXISTS #Fact;
SELECT o.Row_ID, m.Analytical_Customer_ID, o.Order_Date,
       CAST(o.Sales AS decimal(28,12)) AS Sales,
       CAST(o.Profit AS decimal(28,12)) AS Profit,
       CAST(o.Discount AS float) AS Discount
INTO #Fact
FROM dbo.New_Orders o
JOIN dbo.Customer_Identity_Map m ON m.Raw_Customer_ID=o.Customer_ID
WHERE o.Order_Date<'2024-01-01';
IF (SELECT COUNT(*) FROM #Fact)<>48247 OR
   (SELECT COUNT(DISTINCT Row_ID) FROM #Fact)<>48247
    THROW 53202,'Eligible fact grain mismatch.',1;
CREATE CLUSTERED INDEX CX_Fact ON #Fact(Analytical_Customer_ID,Order_Date);

-- Sales alone can favor accounts that generated losses. Bring source-reported
-- profit into the customer profile before recommending marketing investment.
-- Mean_Line_Discount is descriptive, NOT an estimate of discount elasticity.
DROP TABLE IF EXISTS #CustomerProfit;
SELECT Analytical_Customer_ID,
       SUM(Profit) AS Profit_Value,
       SUM(CASE WHEN Profit<0 THEN 1 ELSE 0 END) AS Negative_Profit_Lines,
       COUNT(*) AS Purchase_Lines,
       AVG(Discount) AS Mean_Line_Discount
INTO #CustomerProfit
FROM #Fact GROUP BY Analytical_Customer_ID;
CREATE UNIQUE CLUSTERED INDEX CX_CP ON #CustomerProfit(Analytical_Customer_ID);

-- Multiple purchased product lines on one date count as ONE purchase day.
-- This prevents a large basket from appearing as many separate visits.
DROP TABLE IF EXISTS #Days;
SELECT DISTINCT Analytical_Customer_ID,Order_Date INTO #Days FROM #Fact;
CREATE UNIQUE CLUSTERED INDEX CX_Days ON #Days(Analytical_Customer_ID,Order_Date);

-- Compare each profile's recent inactivity with their own historical gaps.
-- Median is less distorted by exceptionally long gaps than the average;
-- neither statistic alone establishes likely churn.
DROP TABLE IF EXISTS #Rhythm;
;WITH DayGaps AS (
    SELECT Analytical_Customer_ID,
           DATEDIFF(day,LAG(Order_Date) OVER(
                 PARTITION BY Analytical_Customer_ID ORDER BY Order_Date),Order_Date) AS Gap_Days
    FROM #Days
), ValidGaps AS (
    SELECT Analytical_Customer_ID,Gap_Days FROM DayGaps WHERE Gap_Days IS NOT NULL
), Windows AS (
    SELECT Analytical_Customer_ID,
           AVG(CAST(Gap_Days AS float)) OVER(PARTITION BY Analytical_Customer_ID) AS Avg_Gap,
           PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY Gap_Days)
               OVER(PARTITION BY Analytical_Customer_ID) AS Median_Gap
    FROM ValidGaps
)
SELECT DISTINCT Analytical_Customer_ID,Avg_Gap,Median_Gap
INTO #Rhythm FROM Windows;
CREATE UNIQUE CLUSTERED INDEX CX_Rhythm ON #Rhythm(Analytical_Customer_ID);

-- Combine historical RFM, reported profit and purchase rhythm once at
-- analytical-profile grain. Rank Monetary with a stable ID tiebreaker so
-- the Top 20% shortlist has reproducible membership.
DROP TABLE IF EXISTS #Profiles;
SELECT f.*,p.Profit_Value,p.Negative_Profit_Lines,p.Purchase_Lines,
       p.Mean_Line_Discount,r.Avg_Gap,r.Median_Gap,
       CAST(f.Recency_Value AS float)/NULLIF(r.Avg_Gap,0) AS Avg_Gap_Ratio,
       CAST(f.Recency_Value AS float)/NULLIF(r.Median_Gap,0) AS Median_Gap_Ratio,
       ROW_NUMBER() OVER(ORDER BY f.Monetary_Value DESC,f.Analytical_Customer_ID) AS Sales_Rank
INTO #Profiles
FROM dbo.Customer_RFM_Final_Pct f
LEFT JOIN #CustomerProfit p ON p.Analytical_Customer_ID=f.Analytical_Customer_ID
LEFT JOIN #Rhythm r ON r.Analytical_Customer_ID=f.Analytical_Customer_ID;
IF (SELECT COUNT(*) FROM #Profiles)<>795 OR
   EXISTS(SELECT 1 FROM #Profiles WHERE Profit_Value IS NULL) OR
   ABS((SELECT SUM(Monetary_Value) FROM #Profiles)-11824457.7705)>0.000001
    THROW 53203,'Customer profile totals/profit join failed.',1;
CREATE UNIQUE CLUSTERED INDEX CX_Profiles ON #Profiles(Analytical_Customer_ID);

-- Q1. Different dimensions of customer engagement and value.
-- BUSINESS DECISION (Q1): distinguish genuinely active high-spend groups
-- from historically valuable profiles whose last purchase was much earlier.
-- Compare behaviour AND profit; segment labels alone hide these differences.
SELECT RFM_Segment,COUNT(*) AS Customers,
       CAST(AVG(CAST(Recency_Value AS float)) AS decimal(10,1)) AS Avg_Recency_Days,
       CAST(AVG(CAST(Frequency_Value AS float)) AS decimal(10,1)) AS Avg_Purchase_Days,
       CAST(AVG(Monetary_Value) AS decimal(18,2)) AS Avg_Sales_Per_Customer,
       CAST(SUM(Monetary_Value) AS decimal(18,2)) AS Historical_Sales,
       CAST(SUM(Profit_Value) AS decimal(18,2)) AS Reported_Profit,
       CAST(100.0*SUM(Profit_Value)/NULLIF(SUM(Monetary_Value),0) AS decimal(8,2)) AS Profit_Margin_Pct
FROM #Profiles GROUP BY RFM_Segment ORDER BY Historical_Sales DESC;

-- Q3. 80/20 is a hypothesis: show actual top-10 and top-20 concentration.
-- SUPPORTING EVIDENCE FOR Q3: test whether sales are so concentrated that
-- only a VIP strategy makes sense. This distribution is historical and does
-- not quantify incremental return on marketing spend.
SELECT CASE WHEN Sales_Rank<=80 THEN 'Top 10%'
            WHEN Sales_Rank<=159 THEN 'Next 10%'
            ELSE 'Remaining 80%' END AS Value_Tier,
       COUNT(*) AS Customers,
       CAST(SUM(Monetary_Value) AS decimal(18,2)) AS Historical_Sales,
       CAST(100.0*SUM(Monetary_Value)/SUM(SUM(Monetary_Value)) OVER() AS decimal(8,2)) AS Sales_Share_Pct
FROM #Profiles
GROUP BY CASE WHEN Sales_Rank<=80 THEN 'Top 10%'
              WHEN Sales_Rank<=159 THEN 'Next 10%' ELSE 'Remaining 80%' END
ORDER BY Historical_Sales DESC;

-- Q3. Growth opportunities among engaged customers outside the top-sales tier.
-- This screens for candidates to test, NOT predicted incremental revenue.
-- BUSINESS DECISION (Q3): shortlist recently engaged, profitable profiles
-- outside the highest-sales tier for differentiated development experiments.
-- Potential Loyalist suggests basket expansion to test; Promising suggests
-- repeat-purchase tests. These are hypotheses, not predicted uplift.
SELECT RFM_Segment,
       COUNT(*) AS Growth_Candidate_Profiles,
       CAST(SUM(Monetary_Value) AS decimal(18,2)) AS Historical_Sales,
       CAST(SUM(Profit_Value) AS decimal(18,2)) AS Reported_Profit,
       CAST(AVG(Monetary_Value) AS decimal(18,2)) AS Avg_Sales_Per_Profile,
       CAST(AVG(CAST(Frequency_Value AS float)) AS decimal(10,1)) AS Avg_Purchase_Days,
       CAST(AVG(CAST(Recency_Value AS float)) AS decimal(10,1)) AS Avg_Recency_Days
FROM #Profiles
WHERE Sales_Rank > 159
  AND R_Score >= 4
  AND Profit_Value > 0
  AND RFM_Segment IN ('Potential Loyalist','Promising')
GROUP BY RFM_Segment
ORDER BY Reported_Profit DESC;

-- Q1/Q2 intersection. Engagement labels alone do not define high-value customers.
-- Spending rank and RFM segment are different dimensions: a less-engaged
-- segment can still contain high-sales customers worth closer investigation.
SELECT RFM_Segment,
       SUM(CASE WHEN Sales_Rank<=159 THEN 1 ELSE 0 END) AS High_Sales_Top20,
       COUNT(*) AS Total_Customers,
       CAST(SUM(CASE WHEN Sales_Rank<=159 THEN Monetary_Value ELSE 0 END)
            AS decimal(18,2)) AS Top20_Historical_Sales
FROM #Profiles GROUP BY RFM_Segment ORDER BY Top20_Historical_Sales DESC;

-- Q2. Average vs median gap: demonstrate that signal choice changes the list.
-- BUSINESS DECISION (Q2): flag unusually long inactivity RELATIVE to each
-- profile's own purchase cadence, rather than contacting all At Risk customers.
-- The >=2 heuristic is not a statistically calibrated churn threshold.
SELECT RFM_Segment,COUNT(*) AS Customers,
       COUNT(Avg_Gap_Ratio) AS With_Valid_Gaps,
       SUM(CASE WHEN Avg_Gap_Ratio>=2 THEN 1 ELSE 0 END) AS Flagged_Average,
       SUM(CASE WHEN Median_Gap_Ratio>=2 THEN 1 ELSE 0 END) AS Flagged_Median,
       SUM(CASE WHEN Avg_Gap_Ratio>=2 AND Median_Gap_Ratio>=2 THEN 1 ELSE 0 END)
           AS Flagged_Both
FROM #Profiles GROUP BY RFM_Segment
ORDER BY Flagged_Median DESC,RFM_Segment;

-- Q2. Commercially actionable list: Top20% in attention segments, then
-- tier by actual purchase cadence and reported Profit; no discounts assumed.
-- Narrow the retention audience in two stages: a high-sales attention pool,
-- then P1 only when baseline median-gap ratio >=2 AND reported profit >0.
-- This avoids treating historical revenue as a guaranteed recovery opportunity.
DROP TABLE IF EXISTS #Candidates;
SELECT Analytical_Customer_ID,RFM_Segment,Sales_Rank,
       Recency_Value,Frequency_Value,Monetary_Value,Profit_Value,
       Avg_Gap_Ratio,Median_Gap_Ratio,
       CASE WHEN Median_Gap_Ratio>=2 AND Profit_Value>0
            THEN 'P1_TEST_FIRST' ELSE 'P2_REVIEW_OR_MONITOR' END AS Priority
INTO #Candidates
FROM #Profiles
WHERE Sales_Rank<=159
  AND RFM_Segment IN ('At Risk','Cannot Lose Them','Need Attention');

SELECT Priority,RFM_Segment,COUNT(*) AS Customers,
       CAST(SUM(Monetary_Value) AS decimal(18,2)) AS Historical_Sales,
       CAST(SUM(Profit_Value) AS decimal(18,2)) AS Reported_Profit,
       SUM(CASE WHEN Profit_Value<=0 THEN 1 ELSE 0 END) AS Non_Positive_Profit_Customers
FROM #Candidates
GROUP BY Priority,RFM_Segment ORDER BY Priority,RFM_Segment;

-- Short, bounded pilot list; marketing contact consent is NOT in these files.
-- Output selected P1 records for case review, NOT automatic campaign export.
-- Consent, current activity, product preferences and intervention cost require
-- checks before any offer is launched.
SELECT TOP (20) Analytical_Customer_ID,RFM_Segment,Priority,
       Recency_Value AS Days_Since_Purchase,Frequency_Value AS Purchase_Days,
       CAST(Monetary_Value AS decimal(18,2)) AS Historical_Sales,
       CAST(Profit_Value AS decimal(18,2)) AS Reported_Profit,
       CAST(Median_Gap_Ratio AS decimal(10,2)) AS Median_Gap_Ratio
FROM #Candidates WHERE Priority='P1_TEST_FIRST'
ORDER BY Median_Gap_Ratio DESC,Profit_Value DESC;

-- Reconciliation of the recommended priority tiers.
-- Reconcile the funnel so decision makers can see the shortlist size and
-- verify that P1 and P2 account for every candidate, not an arbitrary subset.
SELECT COUNT(*) AS High_Sales_Attention_Profiles,
       SUM(CASE WHEN Priority='P1_TEST_FIRST' THEN 1 ELSE 0 END) AS P1_Profiles,
       SUM(CASE WHEN Priority='P2_REVIEW_OR_MONITOR' THEN 1 ELSE 0 END) AS P2_Profiles,
       CAST(SUM(Monetary_Value) AS decimal(18,2)) AS Candidate_Historical_Sales
FROM #Candidates;
PRINT 'PASS: findings answer Q1/Q2/Q3. No permanent objects modified.';
