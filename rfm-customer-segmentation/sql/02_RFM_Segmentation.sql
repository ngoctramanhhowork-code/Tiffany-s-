/*
02_RFM_Segmentation.sql | SQL Server 2022+ | [SQL RFM 1]

BUSINESS PURPOSE
Summarize how recently, how often and how much each inferred customer profile
purchased, then assign interpretable RFM segments to support prioritization.

INPUTS: dbo.New_Orders, dbo.Customer_Identity_Map, dbo.segment_scores
        (created/imported and validated in file 01).
OUTPUTS: dbo.Customer_RFM_Snapshot_Pct (versioned table),
         dbo.RFM_Segment_Map and dbo.Customer_RFM_Final_Pct (views).

DECISIONS / LIMITATIONS
- Snapshot as of 2023-12-31; Frequency counts DISTINCT purchase dates,
  not order lines; Monetary sums eligible sales without per-customer rounding.
- PERCENTILE_DISC creates observed-value cutoffs; equal metric values receive
  equal scores, but the resulting score groups need not be equally sized.
- Five is the best score for each dimension. Scores measure relative historical
  position, NOT churn probability or expected future revenue.
- The three conflicting lookup codes use a documented project-level choice.
- A new percentile snapshot is compared with an existing one rather than
  overwriting it; the legacy NTILE snapshot remains separate.
- Run the full script after file 01 in one SSMS query window.
*/
USE [SQL RFM 1];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @AsOfDate date = '2023-12-31';
DECLARE @ExpectedSales decimal(28,4) = 11824457.7705;

-- Fail before scoring if the filtered order base, inferred identity map or
-- business segment lookup is unavailable; otherwise scores may look valid
-- while referring to a different population or incomplete segment rules.
IF OBJECT_ID('dbo.New_Orders','V') IS NULL OR
   OBJECT_ID('dbo.Customer_Identity_Map','V') IS NULL OR
   OBJECT_ID('dbo.segment_scores','U') IS NULL
    THROW 53101, 'Run 01_Data_Preparation.sql and import segment_scores first.', 1;

-- A. Read eligible orders and customer mapping only once.
-- Each raw order line must map to one inferred profile; duplicate mappings
-- would double-count sales and purchase days. Cache the join inputs to make
-- this invariant easy to test before computing customer-level metrics.
DROP TABLE IF EXISTS #CustomerMap;
SELECT Raw_Customer_ID, Analytical_Customer_ID
INTO #CustomerMap FROM dbo.Customer_Identity_Map;
IF EXISTS (SELECT 1 FROM #CustomerMap
           GROUP BY Raw_Customer_ID HAVING COUNT(*) <> 1)
    THROW 53102, 'Duplicate customer mappings.', 1;
CREATE UNIQUE CLUSTERED INDEX CX_CM ON #CustomerMap(Raw_Customer_ID);

-- The as-of filter prevents future purchases leaking into the historical
-- snapshot. Compare rows, unique row IDs, profiles and sales against file 01
-- before any customer receives an RFM score.
DROP TABLE IF EXISTS #Eligible;
SELECT o.Row_ID, m.Analytical_Customer_ID, o.Order_Date,
       CAST(o.Sales AS decimal(28,12)) AS Sales
INTO #Eligible
FROM dbo.New_Orders o
JOIN #CustomerMap m ON o.Customer_ID=m.Raw_Customer_ID
WHERE o.Order_Date < DATEADD(day,1,@AsOfDate);
IF (SELECT COUNT_BIG(*) FROM #Eligible) <> 48247 OR
   (SELECT COUNT_BIG(DISTINCT Row_ID) FROM #Eligible) <> 48247 OR
   (SELECT COUNT(DISTINCT Analytical_Customer_ID) FROM #Eligible) <> 795 OR
   ABS((SELECT SUM(Sales) FROM #Eligible)-@ExpectedSales) > 0.000001
    THROW 53103, 'Eligible input differs from the verified data baseline.', 1;

-- B. Keep business definitions unchanged when changing only scoring method.
-- Define the measurement grain explicitly: Recency describes elapsed time,
-- Frequency describes distinct purchasing days, and Monetary is total sales.
-- Keeping these definitions fixed isolates the effect of changing scoring.
DROP TABLE IF EXISTS #RFMBase;
SELECT Analytical_Customer_ID,
       DATEDIFF(day,MAX(Order_Date),@AsOfDate) AS Recency_Value,
       COUNT(DISTINCT Order_Date) AS Frequency_Value,
       SUM(Sales) AS Monetary_Value
INTO #RFMBase
FROM #Eligible GROUP BY Analytical_Customer_ID;

-- C. PERCENTILE_DISC: four observed-value cutoffs for each R/F/M measure.
-- Using <= on each cutoff means tied customers ALWAYS receive equal scores.
-- Business trade-off: prioritize consistent treatment of tied behaviour
-- over forcing five equal-sized groups. Cutoffs are learned from the same
-- snapshot and should be versioned if scores are tracked over time.
DECLARE @R20 int, @R40 int, @R60 int, @R80 int,
        @F20 int, @F40 int, @F60 int, @F80 int,
        @M20 decimal(38,12), @M40 decimal(38,12),
        @M60 decimal(38,12), @M80 decimal(38,12);
;WITH Cutoffs AS (
    SELECT
        PERCENTILE_DISC(0.2) WITHIN GROUP (ORDER BY Recency_Value) OVER() AS R20,
        PERCENTILE_DISC(0.4) WITHIN GROUP (ORDER BY Recency_Value) OVER() AS R40,
        PERCENTILE_DISC(0.6) WITHIN GROUP (ORDER BY Recency_Value) OVER() AS R60,
        PERCENTILE_DISC(0.8) WITHIN GROUP (ORDER BY Recency_Value) OVER() AS R80,
        PERCENTILE_DISC(0.2) WITHIN GROUP (ORDER BY Frequency_Value) OVER() AS F20,
        PERCENTILE_DISC(0.4) WITHIN GROUP (ORDER BY Frequency_Value) OVER() AS F40,
        PERCENTILE_DISC(0.6) WITHIN GROUP (ORDER BY Frequency_Value) OVER() AS F60,
        PERCENTILE_DISC(0.8) WITHIN GROUP (ORDER BY Frequency_Value) OVER() AS F80,
        PERCENTILE_DISC(0.2) WITHIN GROUP (ORDER BY Monetary_Value) OVER() AS M20,
        PERCENTILE_DISC(0.4) WITHIN GROUP (ORDER BY Monetary_Value) OVER() AS M40,
        PERCENTILE_DISC(0.6) WITHIN GROUP (ORDER BY Monetary_Value) OVER() AS M60,
        PERCENTILE_DISC(0.8) WITHIN GROUP (ORDER BY Monetary_Value) OVER() AS M80
    FROM #RFMBase
)
SELECT @R20=MAX(R20),@R40=MAX(R40),@R60=MAX(R60),@R80=MAX(R80),
       @F20=MAX(F20),@F40=MAX(F40),@F60=MAX(F60),@F80=MAX(F80),
       @M20=MAX(M20),@M40=MAX(M40),@M60=MAX(M60),@M80=MAX(M80)
FROM Cutoffs;

SELECT @R20 AS Recency_P20, @R40 AS Recency_P40,
       @R60 AS Recency_P60, @R80 AS Recency_P80,
       @F20 AS Frequency_P20, @F40 AS Frequency_P40,
       @F60 AS Frequency_P60, @F80 AS Frequency_P80,
       CAST(@M20 AS decimal(18,2)) AS Monetary_P20,
       CAST(@M40 AS decimal(18,2)) AS Monetary_P40,
       CAST(@M60 AS decimal(18,2)) AS Monetary_P60,
       CAST(@M80 AS decimal(18,2)) AS Monetary_P80;

DROP TABLE IF EXISTS #Scored;
;WITH Scores AS (
    SELECT b.*,
      CASE WHEN Recency_Value <= @R20 THEN 5 WHEN Recency_Value <= @R40 THEN 4
           WHEN Recency_Value <= @R60 THEN 3 WHEN Recency_Value <= @R80 THEN 2
           ELSE 1 END AS R_Score,
      CASE WHEN Frequency_Value <= @F20 THEN 1 WHEN Frequency_Value <= @F40 THEN 2
           WHEN Frequency_Value <= @F60 THEN 3 WHEN Frequency_Value <= @F80 THEN 4
           ELSE 5 END AS F_Score,
      CASE WHEN Monetary_Value <= @M20 THEN 1 WHEN Monetary_Value <= @M40 THEN 2
           WHEN Monetary_Value <= @M60 THEN 3 WHEN Monetary_Value <= @M80 THEN 4
           ELSE 5 END AS M_Score
    FROM #RFMBase b
)
SELECT @AsOfDate AS Snapshot_Date, s.*,
       CAST(CONCAT(R_Score,F_Score,M_Score) AS varchar(3)) AS RFM_Code
INTO #Scored FROM Scores s;

IF (SELECT COUNT(*) FROM #Scored) <> 795 OR
   ABS((SELECT SUM(Monetary_Value) FROM #Scored)-@ExpectedSales) > 0.000001 OR
   EXISTS (SELECT 1 FROM #Scored GROUP BY Recency_Value HAVING COUNT(DISTINCT R_Score)>1) OR
   EXISTS (SELECT 1 FROM #Scored GROUP BY Frequency_Value HAVING COUNT(DISTINCT F_Score)>1) OR
   EXISTS (SELECT 1 FROM #Scored GROUP BY Monetary_Value HAVING COUNT(DISTINCT M_Score)>1)
    THROW 53104, 'RFM score validation failed (count/revenue/ties).', 1;

-- D. Resolve three documented source lookup conflicts, without modifying CSV.
-- Codes 231/241/251 have conflicting labels in the supplied lookup. Use
-- the explicitly chosen label to guarantee one segment per RFM code.
-- This is a business mapping decision, not proof one label is objectively right.
DROP TABLE IF EXISTS #SegmentMap;
SELECT DISTINCT CAST(Scores AS varchar(3)) AS RFM_Code,
       CASE WHEN TRY_CONVERT(int,Scores) IN (231,241,251)
            THEN 'About To Sleep' ELSE Segment END AS Segment
INTO #SegmentMap FROM dbo.segment_scores;
IF (SELECT COUNT(*) FROM #SegmentMap) <> 125 OR
   (SELECT COUNT(DISTINCT RFM_Code) FROM #SegmentMap) <> 125 OR
   (SELECT COUNT(DISTINCT Segment) FROM #SegmentMap) <> 11 OR
   EXISTS (SELECT 1 FROM #Scored s LEFT JOIN #SegmentMap m ON s.RFM_Code=m.RFM_Code
           WHERE m.RFM_Code IS NULL)
    THROW 53105, 'Segment map has missing/duplicate codes.', 1;

-- E. Versioned snapshot: create once, verify all attributes on subsequent runs.
-- Do not silently rewrite customer history after changing methodology.
-- A repeat run must reproduce the persisted percentile snapshot, while the
-- previous NTILE baseline remains available for sensitivity comparisons.
IF OBJECT_ID(N'dbo.Customer_RFM_Snapshot_Pct',N'U') IS NULL
BEGIN
    SELECT Snapshot_Date, Analytical_Customer_ID, Recency_Value, Frequency_Value,
           Monetary_Value, R_Score, F_Score, M_Score, RFM_Code
    INTO dbo.Customer_RFM_Snapshot_Pct FROM #Scored;
    CREATE UNIQUE CLUSTERED INDEX CX_RFM_Pct
      ON dbo.Customer_RFM_Snapshot_Pct(Snapshot_Date,Analytical_Customer_ID);
    PRINT 'Created versioned percentile snapshot; legacy NTILE snapshot preserved.';
END
ELSE
BEGIN
    IF EXISTS (
        SELECT 1 FROM #Scored n
        FULL OUTER JOIN dbo.Customer_RFM_Snapshot_Pct p
          ON n.Analytical_Customer_ID=p.Analytical_Customer_ID
         AND n.Snapshot_Date=p.Snapshot_Date
        WHERE n.Analytical_Customer_ID IS NULL OR p.Analytical_Customer_ID IS NULL
           OR n.Recency_Value<>p.Recency_Value OR n.Frequency_Value<>p.Frequency_Value
           OR ABS(n.Monetary_Value-p.Monetary_Value)>0.000001
           OR n.RFM_Code<>p.RFM_Code
    ) OR (SELECT COUNT(*) FROM dbo.Customer_RFM_Snapshot_Pct)<>795
        THROW 53106, 'Existing percentile snapshot differs: stop and investigate.', 1;
    PRINT 'Versioned percentile snapshot matches; no overwrite.';
END;

-- Publish a deterministic, one-code-to-one-segment lookup so downstream
-- business analysis uses the same documented naming rules as scoring.
EXEC sys.sp_executesql N'CREATE OR ALTER VIEW dbo.RFM_Segment_Map AS
SELECT DISTINCT CAST(Scores AS varchar(3)) AS RFM_Code,
CASE WHEN TRY_CONVERT(int,Scores) IN (231,241,251)
     THEN ''About To Sleep'' ELSE Segment END AS Segment
FROM dbo.segment_scores';

-- Expose customer metrics alongside readable segment names; the segments
-- summarize past behaviour and must not be presented as churn probabilities.
EXEC sys.sp_executesql N'CREATE OR ALTER VIEW dbo.Customer_RFM_Final_Pct AS
SELECT s.Snapshot_Date,s.Analytical_Customer_ID,s.Recency_Value,s.Frequency_Value,
       s.Monetary_Value,s.R_Score,s.F_Score,s.M_Score,s.RFM_Code,
       m.Segment AS RFM_Segment
FROM dbo.Customer_RFM_Snapshot_Pct s
LEFT JOIN dbo.RFM_Segment_Map m ON m.RFM_Code=s.RFM_Code';

-- F. Two business-facing outputs: integrity, then segment behavioural profiles.
-- Report completeness first, then compare observed segment characteristics.
-- A sound business interpretation starts with exactly one mapped row per
-- profile and preserved historical sales totals.
SELECT COUNT(*) AS Customers,COUNT(DISTINCT Analytical_Customer_ID) AS Unique_Customers,
       COUNT(DISTINCT RFM_Segment) AS Segments,
       SUM(CASE WHEN RFM_Segment IS NULL THEN 1 ELSE 0 END) AS Unmapped,
       CAST(SUM(Monetary_Value) AS decimal(18,2)) AS Historical_Sales
FROM dbo.Customer_RFM_Final_Pct;

SELECT RFM_Segment, COUNT(*) AS Customers,
       CAST(SUM(Monetary_Value) AS decimal(18,2)) AS Historical_Sales,
       CAST(100.0*SUM(Monetary_Value)/SUM(SUM(Monetary_Value)) OVER() AS decimal(7,2)) AS Sales_Share_Pct,
       CAST(AVG(CAST(Recency_Value AS float)) AS decimal(10,1)) AS Avg_Recency_Days,
       CAST(AVG(CAST(Frequency_Value AS float)) AS decimal(10,1)) AS Avg_Purchase_Days,
       CAST(AVG(Monetary_Value) AS decimal(18,2)) AS Avg_Sales_Per_Customer
FROM dbo.Customer_RFM_Final_Pct
GROUP BY RFM_Segment ORDER BY Historical_Sales DESC;
PRINT 'PASS: percentile scoring and 11-segment map. 5=best, ties stay together.';
