/*
02_RFM_Segmentation.sql | SQL Server 2022+ | [SQL RFM 1]

PURPOSE
  From 01_Data_Preparation.sql outputs, compute the 2023-12-31 RFM
  snapshot, resolve the three known segment-lookup conflicts, and expose
  dbo.Customer_RFM_Final.

INPUTS (must already exist)
  dbo.New_Orders (view), dbo.Customer_Identity_Map (view),
  dbo.segment_scores (table).

OUTPUTS
  dbo.Customer_RFM_Snapshot (table; created ONLY if missing),
  dbo.RFM_Segment_Map (view), dbo.Customer_RFM_Final (view).

SAFETY & ASSUMPTIONS
  - Run the ENTIRE file in ONE SSMS query window/session.
  - Existing snapshot is NEVER dropped or overwritten: recomputed data
    must match it or the script stops.
  - Baseline date = 2023-12-31; eligible orders are dated BEFORE 2024-01-01.
  - Recency = days since last order; Frequency = distinct purchase DATES;
    Monetary = sum of sales BEFORE per-customer rounding.
  - Scoring uses deterministic NTILE(5); same raw metric may cross a quintile
    boundary (this trade-off is examined in the sensitivity analysis).
  - Three source lookup conflicts (231/241/251) are assigned to About To Sleep.
  - This is a dataset-specific 795-profile baseline, not a general ETL loader.
*/

USE [SQL RFM 1];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @AsOfDate date = '2023-12-31';
DECLARE @ExpectedSales decimal(28, 4) = 11824457.7705;

-- 00. FAIL-FAST DEPENDENCY CHECKS -------------------------------------------
IF OBJECT_ID(N'dbo.New_Orders', N'V') IS NULL
    THROW 53001, 'Missing dbo.New_Orders. Run 01_Data_Preparation.sql.', 1;
IF OBJECT_ID(N'dbo.Customer_Identity_Map', N'V') IS NULL
    THROW 53002, 'Missing dbo.Customer_Identity_Map. Run 01_Data_Preparation.sql.', 1;
IF OBJECT_ID(N'dbo.segment_scores', N'U') IS NULL
    THROW 53003, 'Missing dbo.segment_scores. Import segment_scores.csv.', 1;

-- 01. CACHE CUSTOMER MAPPING AND ELIGIBLE ORDERS ONCE -----------------------
DROP TABLE IF EXISTS #RFM_CustomerMap;
SELECT Raw_Customer_ID, Analytical_Customer_ID
INTO #RFM_CustomerMap
FROM dbo.Customer_Identity_Map;

IF EXISTS (
    SELECT 1 FROM #RFM_CustomerMap
    GROUP BY Raw_Customer_ID HAVING COUNT(*) <> 1
)
    THROW 53004, 'Customer identity mapping is not 1-to-1 at raw-ID grain.', 1;

CREATE UNIQUE CLUSTERED INDEX CX_RFM_CustomerMap
    ON #RFM_CustomerMap(Raw_Customer_ID);

DROP TABLE IF EXISTS #RFM_Orders;
SELECT
    o.Row_ID,
    m.Analytical_Customer_ID,
    o.Order_Date,
    o.Sales
INTO #RFM_Orders
FROM dbo.New_Orders AS o
JOIN #RFM_CustomerMap AS m
  ON o.Customer_ID = m.Raw_Customer_ID
WHERE o.Order_Date < DATEADD(day, 1, @AsOfDate);

IF (SELECT COUNT_BIG(*) FROM #RFM_Orders) <> 48247
    THROW 53005, 'Eligible order line count has drifted from 48,247.', 1;
IF (SELECT COUNT_BIG(DISTINCT Row_ID) FROM #RFM_Orders) <> 48247
    THROW 53006, 'Order line join duplicated or lost Row_ID uniqueness.', 1;
IF (SELECT COUNT(DISTINCT Analytical_Customer_ID) FROM #RFM_Orders) <> 795
    THROW 53007, 'Expected 795 analytical customer profiles.', 1;
IF ABS((SELECT SUM(CAST(Sales AS decimal(28, 12))) FROM #RFM_Orders)
       - CAST(@ExpectedSales AS decimal(28, 12))) > 0.000001
    THROW 53008, 'Eligible sales differ from the validated baseline.', 1;

-- 02. ONE RFM AGGREGATION + ONE SCORING PASS -------------------------------
DROP TABLE IF EXISTS #RFM_Base;
SELECT
    CAST(Analytical_Customer_ID AS nvarchar(50)) AS Analytical_Customer_ID,
    DATEDIFF(day, MAX(Order_Date), @AsOfDate) AS Recency_Value,
    COUNT(DISTINCT Order_Date) AS Frequency_Value,
    SUM(CAST(Sales AS decimal(28, 12))) AS Monetary_Value
INTO #RFM_Base
FROM #RFM_Orders
GROUP BY Analytical_Customer_ID;

DROP TABLE IF EXISTS #RFM_Scored;
;WITH Scored AS (
    SELECT
        Analytical_Customer_ID, Recency_Value, Frequency_Value, Monetary_Value,
        NTILE(5) OVER (
            ORDER BY Recency_Value DESC, Analytical_Customer_ID
        ) AS R_Score,
        NTILE(5) OVER (
            ORDER BY Frequency_Value ASC, Analytical_Customer_ID
        ) AS F_Score,
        NTILE(5) OVER (
            ORDER BY Monetary_Value ASC, Analytical_Customer_ID
        ) AS M_Score
    FROM #RFM_Base
)
SELECT
    @AsOfDate AS Snapshot_Date,
    Analytical_Customer_ID, Recency_Value, Frequency_Value, Monetary_Value,
    R_Score, F_Score, M_Score,
    CAST(CONCAT(R_Score, F_Score, M_Score) AS varchar(3)) AS RFM_Code
INTO #RFM_Scored
FROM Scored;

IF (SELECT COUNT(*) FROM #RFM_Scored) <> 795
    OR (SELECT COUNT(DISTINCT Analytical_Customer_ID) FROM #RFM_Scored) <> 795
    THROW 53009, 'RFM scored customer count or key uniqueness failed.', 1;
IF EXISTS (SELECT 1 FROM #RFM_Scored WHERE
    R_Score NOT BETWEEN 1 AND 5 OR F_Score NOT BETWEEN 1 AND 5
    OR M_Score NOT BETWEEN 1 AND 5 OR Recency_Value < 0)
    THROW 53010, 'Invalid RFM scores or recency.', 1;
IF ABS((SELECT SUM(Monetary_Value) FROM #RFM_Scored)
       - CAST(@ExpectedSales AS decimal(38, 12))) > 0.000001
    THROW 53011, 'RFM Monetary does not reconcile to eligible sales.', 1;

-- 03. PERSIST ONCE; OTHERWISE COMPARE TO EXISTING SNAPSHOT -----------------
IF OBJECT_ID(N'dbo.Customer_RFM_Snapshot', N'U') IS NULL
BEGIN
    BEGIN TRY
        BEGIN TRAN;
        SELECT Snapshot_Date, Analytical_Customer_ID, Recency_Value,
               Frequency_Value, Monetary_Value, R_Score, F_Score,
               M_Score, RFM_Code
        INTO dbo.Customer_RFM_Snapshot
        FROM #RFM_Scored;

        CREATE UNIQUE CLUSTERED INDEX CX_Customer_RFM_Snapshot
            ON dbo.Customer_RFM_Snapshot(Snapshot_Date, Analytical_Customer_ID);
        COMMIT TRAN;
        PRINT 'Created dbo.Customer_RFM_Snapshot (baseline 2023-12-31).';
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        THROW;
    END CATCH;
END
ELSE
BEGIN
    IF EXISTS (
        SELECT 1
        FROM #RFM_Scored AS n
        FULL OUTER JOIN dbo.Customer_RFM_Snapshot AS p
          ON p.Snapshot_Date = n.Snapshot_Date
         AND p.Analytical_Customer_ID = n.Analytical_Customer_ID
        WHERE n.Analytical_Customer_ID IS NULL
           OR p.Analytical_Customer_ID IS NULL
           OR p.Recency_Value IS NULL OR p.Frequency_Value IS NULL
           OR p.Monetary_Value IS NULL OR p.RFM_Code IS NULL
           OR p.Recency_Value <> n.Recency_Value
           OR p.Frequency_Value <> n.Frequency_Value
           OR ABS(CAST(p.Monetary_Value AS float)
                - CAST(n.Monetary_Value AS float)) > 0.000001
           OR p.R_Score <> n.R_Score
           OR p.F_Score <> n.F_Score
           OR p.M_Score <> n.M_Score
           OR p.RFM_Code <> n.RFM_Code
    ) OR (SELECT COUNT_BIG(*) FROM dbo.Customer_RFM_Snapshot) <> 795
        THROW 53012, 'Existing RFM snapshot differs. Investigate; no overwrite performed.', 1;
    PRINT 'Existing dbo.Customer_RFM_Snapshot matches recomputed baseline; preserved.';
END;

-- 04. CREATE CLEAN SEGMENT MAPPING ------------------------------------------
-- Keep source CSV unchanged; normalize only the three documented conflicts.
DROP TABLE IF EXISTS #RFM_Segment_Map;
SELECT DISTINCT
    CAST(Scores AS varchar(3)) AS RFM_Code,
    CASE WHEN TRY_CONVERT(int, Scores) IN (231, 241, 251)
         THEN 'About To Sleep' ELSE Segment END AS Segment
INTO #RFM_Segment_Map
FROM dbo.segment_scores;

IF EXISTS (
    SELECT 1 FROM #RFM_Segment_Map
    WHERE RFM_Code IS NULL OR Segment IS NULL
       OR LEN(RFM_Code) <> 3
       OR SUBSTRING(RFM_Code, 1, 1) NOT BETWEEN '1' AND '5'
       OR SUBSTRING(RFM_Code, 2, 1) NOT BETWEEN '1' AND '5'
       OR SUBSTRING(RFM_Code, 3, 1) NOT BETWEEN '1' AND '5'
) OR (SELECT COUNT(*) FROM #RFM_Segment_Map) <> 125
   OR (SELECT COUNT(DISTINCT RFM_Code) FROM #RFM_Segment_Map) <> 125
   OR (SELECT COUNT(DISTINCT Segment) FROM #RFM_Segment_Map) <> 11
    THROW 53013, 'Segment lookup must contain 125 unique RFM codes and 11 segments.', 1;

IF EXISTS (
    SELECT 1 FROM #RFM_Scored AS s
    LEFT JOIN #RFM_Segment_Map AS m ON m.RFM_Code = s.RFM_Code
    WHERE m.RFM_Code IS NULL
)
    THROW 53014, 'One or more RFM codes have no segment mapping.', 1;

EXEC sys.sp_executesql N'
CREATE OR ALTER VIEW dbo.RFM_Segment_Map AS
SELECT DISTINCT
    CAST(Scores AS varchar(3)) AS RFM_Code,
    CASE WHEN TRY_CONVERT(int, Scores) IN (231,241,251)
         THEN ''About To Sleep'' ELSE Segment END AS Segment
FROM dbo.segment_scores;';

EXEC sys.sp_executesql N'
CREATE OR ALTER VIEW dbo.Customer_RFM_Final AS
SELECT s.Snapshot_Date, s.Analytical_Customer_ID,
       s.Recency_Value, s.Frequency_Value, s.Monetary_Value,
       s.R_Score, s.F_Score, s.M_Score, s.RFM_Code,
       m.Segment AS RFM_Segment
FROM dbo.Customer_RFM_Snapshot AS s
LEFT JOIN dbo.RFM_Segment_Map AS m
  ON s.RFM_Code = m.RFM_Code;';

-- 05. TWO CONCISE FINAL RESULTS ---------------------------------------------
-- Result 1: dataset integrity. Result 2: 11-segment business summary.
EXEC sys.sp_executesql N'
SELECT COUNT_BIG(*) AS Total_Customers,
       COUNT_BIG(DISTINCT Analytical_Customer_ID) AS Unique_Customers,
       COUNT(DISTINCT RFM_Segment) AS Total_Segments,
       SUM(CASE WHEN RFM_Segment IS NULL THEN 1 ELSE 0 END) AS Unmapped_Customers,
       SUM(Monetary_Value) AS Total_Monetary
FROM dbo.Customer_RFM_Final;

SELECT RFM_Segment,
       COUNT(*) AS Customers,
       ROUND(SUM(Monetary_Value), 2) AS Historical_Revenue,
       ROUND(AVG(Monetary_Value), 2) AS Avg_Revenue_Per_Customer,
       ROUND(AVG(CAST(Recency_Value AS float)), 1) AS Avg_Recency,
       ROUND(AVG(CAST(Frequency_Value AS float)), 1) AS Avg_Frequency,
       ROUND(100.0 * SUM(Monetary_Value)
             / NULLIF(SUM(SUM(Monetary_Value)) OVER (),0),2) AS Revenue_Share_Pct
FROM dbo.Customer_RFM_Final
GROUP BY RFM_Segment
ORDER BY Historical_Revenue DESC;';

PRINT 'PASS: 795 distinct customers, 11 RFM segments, no unmapped customers.';
PRINT 'Existing RFM snapshots were not overwritten.';
