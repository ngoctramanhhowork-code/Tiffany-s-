

USE [SQL RFM 1];
GO

SET NOCOUNT ON;

IF OBJECT_ID('dbo.Customer_RFM_Final_Pct','V') IS NULL OR
   OBJECT_ID('dbo.New_Orders','V') IS NULL OR
   OBJECT_ID('dbo.Customer_Identity_Map','V') IS NULL
    THROW 53201,'Run 01 and the revised 02 first.',1;


-- ============================================================
-- STEP 1: PREPARE CUSTOMER TRANSACTION DATA
-- ============================================================

-- Read eligible transactions once.

DROP TABLE IF EXISTS #Fact;

SELECT
    o.Row_ID,
    m.Analytical_Customer_ID,
    o.Order_Date,
    CAST(o.Sales AS decimal(28,12)) AS Sales,
    CAST(o.Profit AS decimal(28,12)) AS Profit,
    CAST(o.Discount AS float) AS Discount

INTO #Fact

FROM dbo.New_Orders o

JOIN dbo.Customer_Identity_Map m
    ON m.Raw_Customer_ID = o.Customer_ID

WHERE o.Order_Date < '2024-01-01';


-- Validate transaction grain.

IF (SELECT COUNT(*) FROM #Fact) <> 48247
   OR (SELECT COUNT(DISTINCT Row_ID) FROM #Fact) <> 48247

    THROW 53202,'Eligible fact grain mismatch.',1;


CREATE CLUSTERED INDEX CX_Fact
ON #Fact(Analytical_Customer_ID, Order_Date);


-- ============================================================
-- STEP 2: CALCULATE CUSTOMER PROFITABILITY
-- ============================================================

DROP TABLE IF EXISTS #CustomerProfit;

SELECT
    Analytical_Customer_ID,

    SUM(Profit) AS Profit_Value,

    SUM(
        CASE
            WHEN Profit < 0 THEN 1
            ELSE 0
        END
    ) AS Negative_Profit_Lines,

    COUNT(*) AS Purchase_Lines,

    AVG(Discount) AS Mean_Line_Discount

INTO #CustomerProfit

FROM #Fact

GROUP BY Analytical_Customer_ID;


CREATE UNIQUE CLUSTERED INDEX CX_CP
ON #CustomerProfit(Analytical_Customer_ID);


-- ============================================================
-- STEP 3: CALCULATE CUSTOMER PURCHASE RHYTHM
-- ============================================================

-- Identify unique purchase dates.

DROP TABLE IF EXISTS #Days;

SELECT DISTINCT
    Analytical_Customer_ID,
    Order_Date

INTO #Days

FROM #Fact;


CREATE UNIQUE CLUSTERED INDEX CX_Days
ON #Days(Analytical_Customer_ID, Order_Date);


-- Calculate the time between purchases.

DROP TABLE IF EXISTS #Rhythm;

;WITH DayGaps AS (
    SELECT
        Analytical_Customer_ID,

        DATEDIFF(
            DAY,

            LAG(Order_Date) OVER (
                PARTITION BY Analytical_Customer_ID
                ORDER BY Order_Date
            ),

            Order_Date
        ) AS Gap_Days

    FROM #Days
),

ValidGaps AS (
    SELECT
        Analytical_Customer_ID,
        Gap_Days

    FROM DayGaps

    WHERE Gap_Days IS NOT NULL
),

Windows AS (
    SELECT
        Analytical_Customer_ID,

        AVG(
            CAST(Gap_Days AS float)
        ) OVER (
            PARTITION BY Analytical_Customer_ID
        ) AS Avg_Gap,

        PERCENTILE_CONT(0.5)
        WITHIN GROUP (
            ORDER BY Gap_Days
        ) OVER (
            PARTITION BY Analytical_Customer_ID
        ) AS Median_Gap

    FROM ValidGaps
)

SELECT DISTINCT
    Analytical_Customer_ID,
    Avg_Gap,
    Median_Gap

INTO #Rhythm

FROM Windows;


CREATE UNIQUE CLUSTERED INDEX CX_Rhythm
ON #Rhythm(Analytical_Customer_ID);


-- ============================================================
-- STEP 4: BUILD CUSTOMER ANALYTICAL PROFILES
-- ============================================================

DROP TABLE IF EXISTS #Profiles;

SELECT
    f.*,

    p.Profit_Value,
    p.Negative_Profit_Lines,
    p.Purchase_Lines,
    p.Mean_Line_Discount,

    r.Avg_Gap,
    r.Median_Gap,

    CAST(f.Recency_Value AS float)
        / NULLIF(r.Avg_Gap, 0)
        AS Avg_Gap_Ratio,

    CAST(f.Recency_Value AS float)
        / NULLIF(r.Median_Gap, 0)
        AS Median_Gap_Ratio,

    ROW_NUMBER() OVER (
        ORDER BY
            f.Monetary_Value DESC,
            f.Analytical_Customer_ID
    ) AS Sales_Rank

INTO #Profiles

FROM dbo.Customer_RFM_Final_Pct f

LEFT JOIN #CustomerProfit p
    ON p.Analytical_Customer_ID = f.Analytical_Customer_ID

LEFT JOIN #Rhythm r
    ON r.Analytical_Customer_ID = f.Analytical_Customer_ID;


-- Validate customer profiles.

IF (SELECT COUNT(*) FROM #Profiles) <> 795
   OR EXISTS (
       SELECT 1
       FROM #Profiles
       WHERE Profit_Value IS NULL
   )
   OR ABS(
       (SELECT SUM(Monetary_Value) FROM #Profiles)
       - 11824457.7705
   ) > 0.000001

    THROW 53203,'Customer profile totals/profit join failed.',1;


CREATE UNIQUE CLUSTERED INDEX CX_Profiles
ON #Profiles(Analytical_Customer_ID);


-- ============================================================
-- BUSINESS QUESTION 1
-- WHO ARE OUR MOST ENGAGED AND VALUABLE CUSTOMERS?
-- ============================================================

-- Compare Recency, Frequency, Monetary and Profit
-- across all RFM segments.

SELECT
    RFM_Segment,

    COUNT(*) AS Customers,

    CAST(
        AVG(CAST(Recency_Value AS float))
        AS decimal(10,1)
    ) AS Avg_Recency_Days,

    CAST(
        AVG(CAST(Frequency_Value AS float))
        AS decimal(10,1)
    ) AS Avg_Purchase_Days,

    CAST(
        AVG(Monetary_Value)
        AS decimal(18,2)
    ) AS Avg_Sales_Per_Customer,

    CAST(
        SUM(Monetary_Value)
        AS decimal(18,2)
    ) AS Historical_Sales,

    CAST(
        SUM(Profit_Value)
        AS decimal(18,2)
    ) AS Reported_Profit,

    CAST(
        100.0 * SUM(Profit_Value)
        / NULLIF(SUM(Monetary_Value), 0)
        AS decimal(8,2)
    ) AS Profit_Margin_Pct

FROM #Profiles

GROUP BY RFM_Segment

ORDER BY Historical_Sales DESC;


-- ============================================================
-- Q3. WHERE CAN WE GROW CUSTOMER VALUE BEYOND RETENTION?
-- ============================================================

-- Explore engaged, profitable profiles outside the Top 20%
-- as potential candidates for customer development tests.
-- This is not a prediction of incremental revenue.

SELECT
    RFM_Segment,

    COUNT(*) AS Growth_Candidate_Profiles,

    CAST(
        SUM(Monetary_Value) AS DECIMAL(18,2)
    ) AS Historical_Sales,

    CAST(
        SUM(Profit_Value) AS DECIMAL(18,2)
    ) AS Reported_Profit,

    CAST(
        AVG(Monetary_Value) AS DECIMAL(18,2)
    ) AS Avg_Sales_Per_Profile,

    CAST(
        AVG(CAST(Frequency_Value AS FLOAT))
        AS DECIMAL(10,1)
    ) AS Avg_Purchase_Days,

    CAST(
        AVG(CAST(Recency_Value AS FLOAT))
        AS DECIMAL(10,1)
    ) AS Avg_Recency_Days

FROM #Profiles

WHERE Sales_Rank > 159
  AND R_Score >= 4
  AND Profit_Value > 0
  AND RFM_Segment IN (
      'Potential Loyalist',
      'Promising'
  )

GROUP BY RFM_Segment
ORDER BY Reported_Profit DESC;


-- ============================================================
-- BUSINESS QUESTIONS 1 & 2
-- HIGH-VALUE CUSTOMERS ACROSS RFM SEGMENTS
-- ============================================================

-- Identify where the top 20% of customers by sales
-- are distributed across RFM segments.

SELECT
    RFM_Segment,

    SUM(
        CASE
            WHEN Sales_Rank <= 159 THEN 1
            ELSE 0
        END
    ) AS High_Sales_Top20,

    COUNT(*) AS Total_Customers,

    CAST(
        SUM(
            CASE
                WHEN Sales_Rank <= 159
                    THEN Monetary_Value
                ELSE 0
            END
        )
        AS decimal(18,2)
    ) AS Top20_Historical_Sales

FROM #Profiles

GROUP BY RFM_Segment

ORDER BY Top20_Historical_Sales DESC;


-- ============================================================
-- BUSINESS QUESTION 2
-- WHERE SHOULD RETENTION EFFORTS START?
-- ============================================================

-- Compare average and median purchase-gap indicators.

SELECT
    RFM_Segment,

    COUNT(*) AS Customers,

    COUNT(Avg_Gap_Ratio) AS With_Valid_Gaps,

    SUM(
        CASE
            WHEN Avg_Gap_Ratio >= 2 THEN 1
            ELSE 0
        END
    ) AS Flagged_Average,

    SUM(
        CASE
            WHEN Median_Gap_Ratio >= 2 THEN 1
            ELSE 0
        END
    ) AS Flagged_Median,

    SUM(
        CASE
            WHEN Avg_Gap_Ratio >= 2
             AND Median_Gap_Ratio >= 2
                THEN 1
            ELSE 0
        END
    ) AS Flagged_Both

FROM #Profiles

GROUP BY RFM_Segment

ORDER BY
    Flagged_Median DESC,
    RFM_Segment;


-- ============================================================
-- STEP 5: BUILD RETENTION PRIORITY LIST
-- ============================================================

-- Identify high-sales customers in attention segments.

-- Prioritize customers with:
-- 1. Top 20% historical sales
-- 2. At Risk, Cannot Lose Them, or Need Attention segment
-- 3. Median purchase-gap ratio >= 2
-- 4. Positive reported Profit

-- These are pilot candidates, not confirmed churn cases.

DROP TABLE IF EXISTS #Candidates;

SELECT
    Analytical_Customer_ID,
    RFM_Segment,
    Sales_Rank,
    Recency_Value,
    Frequency_Value,
    Monetary_Value,
    Profit_Value,
    Avg_Gap_Ratio,
    Median_Gap_Ratio,

    CASE
        WHEN Median_Gap_Ratio >= 2
         AND Profit_Value > 0

            THEN 'P1_TEST_FIRST'

        ELSE 'P2_REVIEW_OR_MONITOR'
    END AS Priority

INTO #Candidates

FROM #Profiles

WHERE Sales_Rank <= 159

  AND RFM_Segment IN (
      'At Risk',
      'Cannot Lose Them',
      'Need Attention'
  );


-- ============================================================
-- STEP 6: SUMMARIZE RETENTION PRIORITIES
-- ============================================================

SELECT
    Priority,
    RFM_Segment,

    COUNT(*) AS Customers,

    CAST(
        SUM(Monetary_Value)
        AS decimal(18,2)
    ) AS Historical_Sales,

    CAST(
        SUM(Profit_Value)
        AS decimal(18,2)
    ) AS Reported_Profit,

    SUM(
        CASE
            WHEN Profit_Value <= 0 THEN 1
            ELSE 0
        END
    ) AS Non_Positive_Profit_Customers

FROM #Candidates

GROUP BY
    Priority,
    RFM_Segment

ORDER BY
    Priority,
    RFM_Segment;


-- ============================================================
-- STEP 7: IDENTIFY CUSTOMERS FOR A RETENTION PILOT
-- ============================================================

-- Marketing contact consent is not available
-- in the provided datasets.

SELECT TOP (20)
    Analytical_Customer_ID,
    RFM_Segment,
    Priority,

    Recency_Value AS Days_Since_Purchase,

    Frequency_Value AS Purchase_Days,

    CAST(
        Monetary_Value AS decimal(18,2)
    ) AS Historical_Sales,

    CAST(
        Profit_Value AS decimal(18,2)
    ) AS Reported_Profit,

    CAST(
        Median_Gap_Ratio AS decimal(10,2)
    ) AS Median_Gap_Ratio

FROM #Candidates

WHERE Priority = 'P1_TEST_FIRST'

ORDER BY
    Median_Gap_Ratio DESC,
    Profit_Value DESC;


-- ============================================================
-- STEP 8: FINAL RETENTION VALIDATION
-- ============================================================

SELECT
    COUNT(*) AS High_Sales_Attention_Profiles,

    SUM(
        CASE
            WHEN Priority = 'P1_TEST_FIRST'
                THEN 1
            ELSE 0
        END
    ) AS P1_Profiles,

    SUM(
        CASE
            WHEN Priority = 'P2_REVIEW_OR_MONITOR'
                THEN 1
            ELSE 0
        END
    ) AS P2_Profiles,

    CAST(
        SUM(Monetary_Value)
        AS decimal(18,2)
    ) AS Candidate_Historical_Sales

FROM #Candidates;


PRINT 'PASS: findings answer Q1/Q2/Q3. No permanent objects modified.';