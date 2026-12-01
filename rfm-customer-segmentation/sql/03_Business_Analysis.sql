/*
03_Business_Analysis.sql | SQL Server 2022+ | [SQL RFM 1]

PURPOSE
  Summarize customer value and purchase rhythm for the fixed 2023-12-31
  RFM snapshot produced by 02_RFM_Segmentation.sql.

READ-ONLY: No permanent tables or views are created, altered or deleted.
  Temporary tables (#) exist only in this SSMS connection.
  Run the whole script in ONE query window (F5).

OUTPUTS (4 result sets)
  1. Historical revenue concentration: top 10%, next 10%, remaining 80%.
  2. Top-20%-value intersection with RFM segments.
  3. Average-gap purchase-rhythm signals by segment.
  4. Average vs median gap sensitivity by segment.

INTERPRETATION
  Monetary = historical retained sales, NOT projected customer lifetime value.
  RFM labels and gap >= 2 flags are descriptive; they do NOT predict churn.
  Purchase gap = calendar days between DISTINCT purchase dates, not order lines.
  Gap measurements use historical purchase dates through the snapshot date;
  no post-snapshot observations are used.
*/

USE [SQL RFM 1];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

-- 00. Dependencies and compact baseline guard ------------------------------
IF OBJECT_ID(N'dbo.Customer_RFM_Final', N'V') IS NULL
    THROW 54001, 'Missing dbo.Customer_RFM_Final. Run 02_RFM_Segmentation.sql.', 1;
IF OBJECT_ID(N'dbo.New_Orders', N'V') IS NULL
    THROW 54002, 'Missing dbo.New_Orders. Run 01_Data_Preparation.sql.', 1;
IF OBJECT_ID(N'dbo.Customer_Identity_Map', N'V') IS NULL
    THROW 54003, 'Missing dbo.Customer_Identity_Map. Run 01_Data_Preparation.sql.', 1;

IF (SELECT COUNT_BIG(*) FROM dbo.Customer_RFM_Final) <> 795
   OR (SELECT COUNT_BIG(DISTINCT Analytical_Customer_ID) FROM dbo.Customer_RFM_Final) <> 795
   OR EXISTS (SELECT 1 FROM dbo.Customer_RFM_Final WHERE RFM_Segment IS NULL)
    THROW 54004, 'Customer RFM baseline mismatch: expected 795 unique, fully mapped customers.', 1;

-- 01. Rank customers ONCE for both value analyses --------------------------
DROP TABLE IF EXISTS #CustomerValue;

SELECT
    f.Analytical_Customer_ID,
    f.RFM_Segment,
    f.Monetary_Value,
    f.Recency_Value,
    f.Frequency_Value,
    ROW_NUMBER() OVER (
        ORDER BY f.Monetary_Value DESC, f.Analytical_Customer_ID
    ) AS Revenue_Rank,
    COUNT_BIG(*) OVER () AS Total_Customers
INTO #CustomerValue
FROM dbo.Customer_RFM_Final AS f;

CREATE UNIQUE CLUSTERED INDEX CX_CustomerValue
    ON #CustomerValue (Analytical_Customer_ID);

-- Output 1: value concentration, mutually exclusive ranks (80 / 79 / 636)
SELECT
    CASE
        WHEN Revenue_Rank <= CEILING(Total_Customers * 0.10) THEN 'Top 10%'
        WHEN Revenue_Rank <= CEILING(Total_Customers * 0.20) THEN 'Next 10%'
        ELSE 'Remaining 80%'
    END AS Value_Tier,
    COUNT(*) AS Customer_Count,
    ROUND(SUM(Monetary_Value), 2) AS Historical_Revenue,
    ROUND(100.0 * SUM(Monetary_Value)
        / NULLIF(SUM(SUM(Monetary_Value)) OVER (), 0), 2) AS Revenue_Share_Pct
FROM #CustomerValue
GROUP BY CASE
        WHEN Revenue_Rank <= CEILING(Total_Customers * 0.10) THEN 'Top 10%'
        WHEN Revenue_Rank <= CEILING(Total_Customers * 0.20) THEN 'Next 10%'
        ELSE 'Remaining 80%'
    END
ORDER BY Historical_Revenue DESC;

-- Output 2: intersection of historical customer value and RFM segments.
-- A customer is Top 20% by historical Monetary (rank <= 159).
SELECT
    RFM_Segment,
    CASE WHEN Revenue_Rank <= CEILING(Total_Customers * 0.20)
         THEN 'Top 20%' ELSE 'Remaining 80%' END AS Value_Tier,
    COUNT(*) AS Customer_Count,
    ROUND(SUM(Monetary_Value), 2) AS Historical_Revenue,
    ROUND(AVG(Monetary_Value), 2) AS Avg_Revenue_Per_Customer,
    ROUND(100.0 * SUM(Monetary_Value)
        / NULLIF(SUM(SUM(Monetary_Value)) OVER (), 0), 2) AS Portfolio_Revenue_Share_Pct
FROM #CustomerValue
GROUP BY RFM_Segment,
    CASE WHEN Revenue_Rank <= CEILING(Total_Customers * 0.20)
         THEN 'Top 20%' ELSE 'Remaining 80%' END
ORDER BY RFM_Segment, Value_Tier;

-- 02. Materialize DISTINCT purchase dates ONCE -----------------------------
-- New_Orders already applies the validated composite return matching rule.
DROP TABLE IF EXISTS #PurchaseDays;
SELECT DISTINCT
    m.Analytical_Customer_ID,
    o.Order_Date
INTO #PurchaseDays
FROM dbo.New_Orders AS o
JOIN dbo.Customer_Identity_Map AS m
  ON o.Customer_ID = m.Raw_Customer_ID
WHERE o.Order_Date < '2024-01-01';

CREATE UNIQUE CLUSTERED INDEX CX_PurchaseDays
    ON #PurchaseDays (Analytical_Customer_ID, Order_Date);

-- Validate purchase-date grain matches the Frequency used in the RFM snapshot.
IF EXISTS (
    SELECT 1
    FROM (
        SELECT Analytical_Customer_ID, COUNT(*) AS Purchase_Days
        FROM #PurchaseDays
        GROUP BY Analytical_Customer_ID
    ) AS p
    FULL OUTER JOIN dbo.Customer_RFM_Final AS f
      ON p.Analytical_Customer_ID = f.Analytical_Customer_ID
    WHERE p.Analytical_Customer_ID IS NULL
       OR f.Analytical_Customer_ID IS NULL
       OR p.Purchase_Days <> f.Frequency_Value
)
    THROW 54005, 'Purchase-day frequencies do not match the RFM snapshot.', 1;

-- 03. Gap statistics ONCE: LAG + average + median --------------------------
DROP TABLE IF EXISTS #CustomerRhythm;

;WITH Gaps AS (
    SELECT
        Analytical_Customer_ID,
        DATEDIFF(day,
            LAG(Order_Date) OVER (
                PARTITION BY Analytical_Customer_ID ORDER BY Order_Date
            ), Order_Date
        ) AS Gap_Days
    FROM #PurchaseDays
),
ValidGaps AS (
    SELECT Analytical_Customer_ID, Gap_Days
    FROM Gaps
    WHERE Gap_Days IS NOT NULL
),
GapWindows AS (
    SELECT
        Analytical_Customer_ID,
        COUNT(*) OVER (PARTITION BY Analytical_Customer_ID) AS Gap_Count,
        AVG(CAST(Gap_Days AS float)) OVER (
            PARTITION BY Analytical_Customer_ID
        ) AS Avg_Purchase_Gap,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY Gap_Days)
            OVER (PARTITION BY Analytical_Customer_ID) AS Median_Purchase_Gap
    FROM ValidGaps
)
SELECT DISTINCT
    Analytical_Customer_ID,
    Gap_Count,
    Avg_Purchase_Gap,
    Median_Purchase_Gap
INTO #CustomerRhythm
FROM GapWindows;

CREATE UNIQUE CLUSTERED INDEX CX_CustomerRhythm
    ON #CustomerRhythm (Analytical_Customer_ID);

-- Customers with <2 distinct purchase days have no measurable gap.
-- Keep them, with NULL ratios, rather than silently dropping customers.
DROP TABLE IF EXISTS #CustomerRatios;
SELECT
    f.Analytical_Customer_ID,
    f.RFM_Segment,
    f.Monetary_Value,
    f.Recency_Value,
    r.Gap_Count,
    r.Avg_Purchase_Gap,
    r.Median_Purchase_Gap,
    CAST(f.Recency_Value AS float)
        / NULLIF(r.Avg_Purchase_Gap, 0) AS Avg_Gap_Ratio,
    CAST(f.Recency_Value AS float)
        / NULLIF(r.Median_Purchase_Gap, 0) AS Median_Gap_Ratio
INTO #CustomerRatios
FROM dbo.Customer_RFM_Final AS f
LEFT JOIN #CustomerRhythm AS r
  ON f.Analytical_Customer_ID = r.Analytical_Customer_ID;

IF (SELECT COUNT(*) FROM #CustomerRatios) <> 795
    THROW 54006, 'Purchase rhythm join changed the analytical customer count.', 1;

-- Output 3: behaviour signal by segment, using average purchase gap.
-- Ratio >= 2 is an EXPLORATORY threshold, not a calibrated churn probability.
;WITH RatiosWithMedian AS (
    SELECT *,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY Avg_Gap_Ratio)
            OVER (PARTITION BY RFM_Segment) AS Segment_Median_Ratio
    FROM #CustomerRatios
)
SELECT
    RFM_Segment,
    COUNT(*) AS Total_Customers,
    COUNT(Avg_Gap_Ratio) AS Customers_With_Valid_Gaps,
    ROUND(AVG(Avg_Gap_Ratio), 2) AS Avg_Ratio,
    ROUND(MAX(Segment_Median_Ratio), 2) AS Median_Ratio,
    SUM(CASE WHEN Avg_Gap_Ratio >= 2 THEN 1 ELSE 0 END) AS Customers_Ratio_2Plus,
    ROUND(100.0 * SUM(CASE WHEN Avg_Gap_Ratio >= 2 THEN 1 ELSE 0 END)
        / NULLIF(COUNT(Avg_Gap_Ratio), 0), 2) AS Pct_Of_Valid_Ratios_2Plus,
    ROUND(SUM(CASE WHEN Avg_Gap_Ratio >= 2 THEN Monetary_Value ELSE 0 END), 2)
        AS Historical_Revenue_Ratio_2Plus
FROM RatiosWithMedian
GROUP BY RFM_Segment
ORDER BY Pct_Of_Valid_Ratios_2Plus DESC, RFM_Segment;

-- Output 4: robustness of the exploratory flag under two definitions of gap.
SELECT
    RFM_Segment,
    COUNT(*) AS Total_Customers,
    SUM(CASE WHEN Avg_Gap_Ratio >= 2 THEN 1 ELSE 0 END) AS Flagged_By_Avg,
    SUM(CASE WHEN Median_Gap_Ratio >= 2 THEN 1 ELSE 0 END) AS Flagged_By_Median,
    SUM(CASE WHEN Avg_Gap_Ratio >= 2 AND Median_Gap_Ratio >= 2
             THEN 1 ELSE 0 END) AS Flagged_By_Both,
    SUM(CASE WHEN (Avg_Gap_Ratio >= 2 AND Median_Gap_Ratio < 2)
               OR (Avg_Gap_Ratio < 2 AND Median_Gap_Ratio >= 2)
             THEN 1 ELSE 0 END) AS Disagreement_Count
FROM #CustomerRatios
GROUP BY RFM_Segment
ORDER BY Flagged_By_Both DESC, RFM_Segment;

PRINT 'PASS: Business analyses returned four result sets; permanent data unchanged.';
