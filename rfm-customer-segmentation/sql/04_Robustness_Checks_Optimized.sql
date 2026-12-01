

USE [SQL RFM 1];
GO
SET NOCOUNT ON;

DECLARE @SnapshotDate date = '2023-12-31';
DECLARE @ExpectedSales decimal(28,4) = 11824457.7705;
DECLARE @DeepCompareToNewOrders bit = 0; -- optional expensive row-level audit
DECLARE @StageStarted datetime2(3) = SYSDATETIME();
RAISERROR('04 started: preparing source keys...', 10, 1) WITH NOWAIT;

-- 00. REQUIRED OBJECTS & BASELINE CHECK ------------------------------------
IF OBJECT_ID(N'dbo.Orders_Clean', N'U') IS NULL
    OR OBJECT_ID(N'dbo.Return_Full', N'U') IS NULL
    OR OBJECT_ID(N'dbo.Customer_Identity_Map', N'V') IS NULL
    OR OBJECT_ID(N'dbo.Customer_RFM_Snapshot', N'U') IS NULL
    OR OBJECT_ID(N'dbo.RFM_Segment_Map', N'V') IS NULL
    THROW 54001, 'Missing dependency. Run 01_Data_Preparation.sql and 02_RFM_Segmentation.sql first.', 1;

IF (SELECT COUNT(*) FROM dbo.Customer_RFM_Snapshot) <> 795
   OR EXISTS (SELECT 1 FROM dbo.Customer_RFM_Snapshot
              WHERE Snapshot_Date <> @SnapshotDate)
   OR EXISTS (SELECT 1 FROM dbo.Customer_RFM_Snapshot
              GROUP BY Analytical_Customer_ID HAVING COUNT(*) <> 1)
   OR (SELECT COUNT(*) FROM dbo.RFM_Segment_Map) <> 125
   OR EXISTS (SELECT 1 FROM dbo.RFM_Segment_Map
              GROUP BY RFM_Code HAVING COUNT(*) <> 1)
    THROW 54002, 'RFM snapshot or segment mapping does not match the validated baseline.', 1;

-- 01. PREPARE KEYS ONCE -----------------------------------------------------
DROP TABLE IF EXISTS #ReturnKeys;
SELECT DISTINCT
    TRIM(Order_ID) AS Order_ID,
    CASE WHEN TRIM(Market) = 'United States' THEN 'US'
         ELSE TRIM(Market) END AS Market
INTO #ReturnKeys
FROM dbo.Return_Full
WHERE TRIM(Returned) = 'Yes';
CREATE UNIQUE CLUSTERED INDEX CX_ReturnKeys ON #ReturnKeys(Order_ID, Market);

DROP TABLE IF EXISTS #CustomerMap;
SELECT Raw_Customer_ID, Analytical_Customer_ID
INTO #CustomerMap
FROM dbo.Customer_Identity_Map;
IF EXISTS (SELECT 1 FROM #CustomerMap
           GROUP BY Raw_Customer_ID HAVING COUNT(*) <> 1)
    THROW 54003, 'Customer identity map has duplicate raw IDs.', 1;
CREATE UNIQUE CLUSTERED INDEX CX_CustomerMap ON #CustomerMap(Raw_Customer_ID);

DROP TABLE IF EXISTS #OrderSource;
SELECT o.Row_ID, o.Customer_ID, m.Analytical_Customer_ID,
       o.Order_Date, CAST(o.Sales AS decimal(28,12)) AS Sales,
       TRIM(o.Order_ID) AS Order_ID, TRIM(o.Market) AS Market
INTO #OrderSource
FROM dbo.Orders_Clean o
LEFT JOIN #CustomerMap m ON o.Customer_ID = m.Raw_Customer_ID
WHERE o.Order_Date < DATEADD(day, 1, @SnapshotDate);
IF EXISTS (SELECT 1 FROM #OrderSource WHERE Analytical_Customer_ID IS NULL)
    THROW 54004, 'Unmapped raw customer IDs in orders.', 1;
IF (SELECT COUNT(*) FROM #OrderSource) <>
   (SELECT COUNT(DISTINCT Row_ID) FROM #OrderSource)
    THROW 54005, 'Order source contains duplicate Row_ID.', 1;
CREATE CLUSTERED INDEX CX_OrderSource ON #OrderSource(Order_ID, Market, Row_ID);

DROP TABLE IF EXISTS #OrderKeyProfile;
SELECT Order_ID, Market, COUNT(DISTINCT Customer_ID) AS Customer_Count
INTO #OrderKeyProfile
FROM #OrderSource
GROUP BY Order_ID, Market;
CREATE UNIQUE CLUSTERED INDEX CX_OrderKeyProfile
    ON #OrderKeyProfile(Order_ID, Market);

DROP TABLE IF EXISTS #OrderFlags;
SELECT o.Row_ID, o.Customer_ID, o.Analytical_Customer_ID,
       o.Order_Date, o.Sales,
       CASE WHEN r.Order_ID IS NOT NULL THEN 1 ELSE 0 END AS Match_Composite,
       CASE WHEN EXISTS (SELECT 1 FROM #ReturnKeys ro
                        WHERE ro.Order_ID = o.Order_ID) THEN 1 ELSE 0 END
            AS Match_Order_Only,
       CASE WHEN r.Order_ID IS NOT NULL AND p.Customer_Count > 1
            THEN 1 ELSE 0 END AS Match_Multi_Customer
INTO #OrderFlags
FROM #OrderSource o
LEFT JOIN #ReturnKeys r
    ON r.Order_ID = o.Order_ID AND r.Market = o.Market
JOIN #OrderKeyProfile p
    ON p.Order_ID = o.Order_ID AND p.Market = o.Market;
CREATE UNIQUE CLUSTERED INDEX CX_OrderFlags ON #OrderFlags(Row_ID);
DECLARE @ElapsedMs int = DATEDIFF(millisecond, @StageStarted, SYSDATETIME());
RAISERROR('Stage 01 complete (prepare keys + flags): %d ms', 10, 1, @ElapsedMs) WITH NOWAIT;
SET @StageStarted = SYSDATETIME();

-- 02. RETURN MATCHING: RECREATE THREE SCENARIOS -----------------------------
-- MAIN_COMPOSITE: drop every matched (Order_ID, Market) line.
-- ORDER_ID_ONLY: drop matched Order_ID regardless of Market.
-- UNIQUE_KEY_ONLY: retain matched lines where key spans multiple raw customers.
DROP TABLE IF EXISTS #ScenarioOrders;
SELECT s.Scenario, o.Row_ID, o.Customer_ID, o.Analytical_Customer_ID,
       o.Order_Date, o.Sales
INTO #ScenarioOrders
FROM #OrderFlags o
CROSS JOIN (VALUES ('MAIN_COMPOSITE'), ('ORDER_ID_ONLY'),
                   ('UNIQUE_KEY_ONLY')) s(Scenario)
WHERE (s.Scenario = 'MAIN_COMPOSITE' AND o.Match_Composite = 0)
   OR (s.Scenario = 'ORDER_ID_ONLY' AND o.Match_Order_Only = 0)
   OR (s.Scenario = 'UNIQUE_KEY_ONLY'
       AND NOT (o.Match_Composite = 1 AND o.Match_Multi_Customer = 0));
CREATE CLUSTERED INDEX CX_ScenarioOrders
    ON #ScenarioOrders(Scenario, Analytical_Customer_ID, Order_Date);

-- Cheap baseline gate: row counts agree with previously validated file 01.
IF (SELECT COUNT_BIG(*) FROM #ScenarioOrders WHERE Scenario = 'MAIN_COMPOSITE') <> 48247
    THROW 54013, 'MAIN_COMPOSITE has unexpected eligible order line count.', 1;

-- Optional DEEP comparison. Disabled by default to avoid evaluating the
-- potentially expensive nested dbo.New_Orders view twice on each run.
-- Baseline scoring is always checked against Customer_RFM_Snapshot below.
IF @DeepCompareToNewOrders = 1
BEGIN
    IF OBJECT_ID(N'dbo.New_Orders', N'V') IS NULL
        THROW 54006, 'Missing dbo.New_Orders for deep comparison.', 1;

    DROP TABLE IF EXISTS #ExpectedNewOrdersIDs;
    SELECT Row_ID INTO #ExpectedNewOrdersIDs
    FROM dbo.New_Orders WHERE Order_Date < '2024-01-01';
    CREATE UNIQUE CLUSTERED INDEX CX_ExpectedNewOrdersIDs
        ON #ExpectedNewOrdersIDs(Row_ID);

    IF EXISTS (
        SELECT Row_ID FROM #ScenarioOrders WHERE Scenario = 'MAIN_COMPOSITE'
        EXCEPT SELECT Row_ID FROM #ExpectedNewOrdersIDs
    ) OR EXISTS (
        SELECT Row_ID FROM #ExpectedNewOrdersIDs
        EXCEPT SELECT Row_ID FROM #ScenarioOrders WHERE Scenario = 'MAIN_COMPOSITE'
    )
        THROW 54006, 'MAIN_COMPOSITE differs from dbo.New_Orders.', 1;
    DROP TABLE #ExpectedNewOrdersIDs;
END;

DECLARE @ElapsedScenariosMs int = DATEDIFF(millisecond, @StageStarted, SYSDATETIME());
RAISERROR('Stage 02 complete (construct scenarios): %d ms', 10, 1, @ElapsedScenariosMs) WITH NOWAIT;
SET @StageStarted = SYSDATETIME();

SELECT Scenario, COUNT(*) AS Order_Lines,
       COUNT(DISTINCT Analytical_Customer_ID) AS Customers,
       SUM(Sales) AS Historical_Monetary
FROM #ScenarioOrders
GROUP BY Scenario
ORDER BY Scenario;

DROP TABLE IF EXISTS #ScenarioBase;
SELECT Scenario, Analytical_Customer_ID,
       DATEDIFF(day, MAX(Order_Date), @SnapshotDate) AS Recency_Value,
       COUNT(DISTINCT Order_Date) AS Frequency_Value,
       SUM(Sales) AS Monetary_Value
INTO #ScenarioBase
FROM #ScenarioOrders
GROUP BY Scenario, Analytical_Customer_ID;
CREATE UNIQUE CLUSTERED INDEX CX_ScenarioBase
    ON #ScenarioBase(Scenario, Analytical_Customer_ID);

DROP TABLE IF EXISTS #ScenarioScoring;
;WITH Ranked AS (
    SELECT b.*,
           NTILE(5) OVER (PARTITION BY Scenario
               ORDER BY Recency_Value DESC, Analytical_Customer_ID) AS R_Score,
           NTILE(5) OVER (PARTITION BY Scenario
               ORDER BY Frequency_Value ASC, Analytical_Customer_ID) AS F_Score,
           NTILE(5) OVER (PARTITION BY Scenario
               ORDER BY Monetary_Value ASC, Analytical_Customer_ID) AS M_Score
    FROM #ScenarioBase b
), Coded AS (
    SELECT *, CAST(CONCAT(R_Score,F_Score,M_Score) AS varchar(3)) AS RFM_Code
    FROM Ranked
)
SELECT c.*, m.Segment AS RFM_Segment
INTO #ScenarioScoring
FROM Coded c
LEFT JOIN dbo.RFM_Segment_Map m ON c.RFM_Code = m.RFM_Code;
CREATE UNIQUE CLUSTERED INDEX CX_ScenarioScoring
    ON #ScenarioScoring(Scenario, Analytical_Customer_ID);
DECLARE @ElapsedRfmMs int = DATEDIFF(millisecond, @StageStarted, SYSDATETIME());
RAISERROR('Stage 03 complete (RFM scoring): %d ms', 10, 1, @ElapsedRfmMs) WITH NOWAIT;
SET @StageStarted = SYSDATETIME();
IF EXISTS (SELECT 1 FROM #ScenarioScoring WHERE RFM_Segment IS NULL)
    THROW 54007, 'A return scenario has unmapped RFM codes.', 1;

-- Strict validation: key, metrics, scores, and Monetary match the snapshot.
IF (SELECT COUNT(*) FROM #ScenarioScoring WHERE Scenario = 'MAIN_COMPOSITE') <> 795
   OR EXISTS (
       SELECT 1 FROM #ScenarioScoring s
       FULL OUTER JOIN dbo.Customer_RFM_Snapshot p
         ON p.Analytical_Customer_ID = s.Analytical_Customer_ID
        AND p.Snapshot_Date = @SnapshotDate
        AND s.Scenario = 'MAIN_COMPOSITE'
       WHERE (s.Scenario = 'MAIN_COMPOSITE' OR s.Scenario IS NULL)
         AND (p.Analytical_Customer_ID IS NULL OR s.Analytical_Customer_ID IS NULL
           OR s.Recency_Value <> p.Recency_Value
           OR s.Frequency_Value <> p.Frequency_Value
           OR ABS(s.Monetary_Value - p.Monetary_Value) > 0.000001
           OR s.RFM_Code <> p.RFM_Code)
   )
    THROW 54008, 'Recomputed baseline disagrees with Customer_RFM_Snapshot.', 1;
IF ABS((SELECT SUM(Monetary_Value) FROM #ScenarioScoring
        WHERE Scenario = 'MAIN_COMPOSITE') - @ExpectedSales) > 0.000001
    THROW 54009, 'Baseline Monetary differs from expected sales.', 1;

-- The two nonbaseline scenarios: changed codes/segments + direct/ranking-only.
SELECT a.Scenario,
       COUNT(*) AS Compared_Customers,
       SUM(CASE WHEN a.RFM_Code <> b.RFM_Code THEN 1 ELSE 0 END)
           AS Changed_RFM_Code,
       SUM(CASE WHEN a.RFM_Segment <> b.RFM_Segment THEN 1 ELSE 0 END)
           AS Changed_Segment,
       SUM(CASE WHEN a.RFM_Segment <> b.RFM_Segment AND
                (a.Recency_Value <> b.Recency_Value OR
                 a.Frequency_Value <> b.Frequency_Value OR
                 ABS(a.Monetary_Value - b.Monetary_Value) > 0.000001)
                THEN 1 ELSE 0 END) AS Segment_Changed_Direct_Metric,
       SUM(CASE WHEN a.RFM_Segment <> b.RFM_Segment AND
                a.Recency_Value = b.Recency_Value AND
                a.Frequency_Value = b.Frequency_Value AND
                ABS(a.Monetary_Value - b.Monetary_Value) <= 0.000001
                THEN 1 ELSE 0 END) AS Segment_Changed_Ranking_Only,
       SUM(a.Monetary_Value - b.Monetary_Value) AS Monetary_Delta
FROM #ScenarioScoring a
JOIN #ScenarioScoring b
  ON b.Scenario = 'MAIN_COMPOSITE'
 AND b.Analytical_Customer_ID = a.Analytical_Customer_ID
WHERE a.Scenario <> 'MAIN_COMPOSITE'
GROUP BY a.Scenario
ORDER BY a.Scenario;

-- 03. IDENTITY GRAIN: NOT A CUSTOMER-BY-CUSTOMER SEGMENT TRANSITION --------
DROP TABLE IF EXISTS #RawCustomerBase;
SELECT Customer_ID AS Raw_Customer_ID,
       MAX(Analytical_Customer_ID) AS Analytical_Customer_ID,
       DATEDIFF(day, MAX(Order_Date), @SnapshotDate) AS Recency_Value,
       COUNT(DISTINCT Order_Date) AS Frequency_Value,
       SUM(Sales) AS Monetary_Value
INTO #RawCustomerBase
FROM #ScenarioOrders
WHERE Scenario = 'MAIN_COMPOSITE'
GROUP BY Customer_ID;

DROP TABLE IF EXISTS #RawRolledUp;
SELECT Analytical_Customer_ID,
       SUM(Monetary_Value) AS Monetary_Value,
       MIN(Recency_Value) AS Recency_Value,
       SUM(Frequency_Value) AS Sum_Raw_Frequency
INTO #RawRolledUp
FROM #RawCustomerBase
GROUP BY Analytical_Customer_ID;

SELECT (SELECT COUNT(*) FROM #RawCustomerBase) AS Raw_Profiles,
       (SELECT COUNT(*) FROM #RawRolledUp) AS Analytical_Profiles,
       (SELECT SUM(Monetary_Value) FROM #RawCustomerBase) AS Raw_Monetary,
       (SELECT SUM(Monetary_Value) FROM #RawRolledUp) AS Merged_Monetary,
       SUM(CASE WHEN ABS(r.Monetary_Value - b.Monetary_Value) > 0.000001
                THEN 1 ELSE 0 END) AS Monetary_Mismatches,
       SUM(CASE WHEN r.Recency_Value <> b.Recency_Value
                THEN 1 ELSE 0 END) AS Recency_Mismatches,
       SUM(CASE WHEN r.Sum_Raw_Frequency <> b.Frequency_Value
                THEN 1 ELSE 0 END) AS Profiles_With_Overlapping_Purchase_Days
FROM #RawRolledUp r
JOIN #ScenarioBase b
  ON b.Scenario = 'MAIN_COMPOSITE'
 AND b.Analytical_Customer_ID = r.Analytical_Customer_ID;

DECLARE @ElapsedIdentityMs int = DATEDIFF(millisecond, @StageStarted, SYSDATETIME());
RAISERROR('Stage 04 partial (identity reconciliation): %d ms', 10, 1, @ElapsedIdentityMs) WITH NOWAIT;
SET @StageStarted = SYSDATETIME();

-- Re-score at RAW ID grain to show segment composition (not 1:1 migrations).
IF (SELECT COUNT(*) FROM #RawCustomerBase) <> 1590
   OR (SELECT COUNT(*) FROM #RawRolledUp) <> 795
    THROW 54011, 'Identity counts differ from the verified 1,590 -> 795 mapping.', 1;

DROP TABLE IF EXISTS #RawScoring;
;WITH RawRanks AS (
    SELECT *,
       NTILE(5) OVER (ORDER BY Recency_Value DESC, Raw_Customer_ID) AS R_Score,
       NTILE(5) OVER (ORDER BY Frequency_Value ASC, Raw_Customer_ID) AS F_Score,
       NTILE(5) OVER (ORDER BY Monetary_Value ASC, Raw_Customer_ID) AS M_Score
    FROM #RawCustomerBase
), RawCodes AS (
    SELECT *, CAST(CONCAT(R_Score,F_Score,M_Score) AS varchar(3)) AS RFM_Code
    FROM RawRanks
)
SELECT r.Raw_Customer_ID, r.Monetary_Value, sm.Segment AS RFM_Segment
INTO #RawScoring
FROM RawCodes r
LEFT JOIN dbo.RFM_Segment_Map sm ON r.RFM_Code = sm.RFM_Code;
IF EXISTS (SELECT 1 FROM #RawScoring WHERE RFM_Segment IS NULL)
    THROW 54012, 'A raw customer RFM code lacks a segment mapping.', 1;

SELECT Identity_Grain, RFM_Segment, COUNT(*) AS Profiles,
       SUM(Monetary_Value) AS Historical_Monetary
FROM (
    SELECT 'ANALYTICAL_795' AS Identity_Grain, RFM_Segment, Monetary_Value
    FROM #ScenarioScoring WHERE Scenario = 'MAIN_COMPOSITE'
    UNION ALL
    SELECT 'RAW_1590', RFM_Segment, Monetary_Value FROM #RawScoring
) x
GROUP BY Identity_Grain, RFM_Segment
ORDER BY RFM_Segment, Identity_Grain;

DECLARE @ElapsedRawMs int = DATEDIFF(millisecond, @StageStarted, SYSDATETIME());
RAISERROR('Stage 04 complete (raw identity scoring): %d ms', 10, 1, @ElapsedRawMs) WITH NOWAIT;
SET @StageStarted = SYSDATETIME();

-- 04. SCORING: NTILE(5) VS TIE-PRESERVING CUME_DIST ------------------------
DROP TABLE IF EXISTS #TieSafeScoring;
;WITH Percentiles AS (
    SELECT b.*,
           CUME_DIST() OVER (ORDER BY Recency_Value DESC) AS R_Pct,
           CUME_DIST() OVER (ORDER BY Frequency_Value ASC) AS F_Pct,
           CUME_DIST() OVER (ORDER BY Monetary_Value ASC) AS M_Pct
    FROM #ScenarioBase b
    WHERE Scenario = 'MAIN_COMPOSITE'
), TieScores AS (
    SELECT *,
           CONVERT(int, CEILING(5.0 * R_Pct)) AS R_Score,
           CONVERT(int, CEILING(5.0 * F_Pct)) AS F_Score,
           CONVERT(int, CEILING(5.0 * M_Pct)) AS M_Score
    FROM Percentiles
), Codes AS (
    SELECT *, CAST(CONCAT(R_Score,F_Score,M_Score) AS varchar(3)) AS RFM_Code
    FROM TieScores
)
SELECT c.*, m.Segment AS RFM_Segment
INTO #TieSafeScoring
FROM Codes c
LEFT JOIN dbo.RFM_Segment_Map m ON c.RFM_Code = m.RFM_Code;
CREATE UNIQUE CLUSTERED INDEX CX_TieSafeScoring
    ON #TieSafeScoring(Analytical_Customer_ID);
IF EXISTS (SELECT 1 FROM #TieSafeScoring WHERE RFM_Segment IS NULL)
    THROW 54010, 'Tie-safe method has unmapped RFM codes.', 1;

SELECT COUNT(*) AS Customers_Compared,
       SUM(CASE WHEN t.R_Score <> n.R_Score THEN 1 ELSE 0 END) AS Changed_R_Score,
       SUM(CASE WHEN t.F_Score <> n.F_Score THEN 1 ELSE 0 END) AS Changed_F_Score,
       SUM(CASE WHEN t.M_Score <> n.M_Score THEN 1 ELSE 0 END) AS Changed_M_Score,
       SUM(CASE WHEN t.RFM_Code <> n.RFM_Code THEN 1 ELSE 0 END) AS Changed_RFM_Code,
       SUM(CASE WHEN t.RFM_Segment <> n.RFM_Segment THEN 1 ELSE 0 END) AS Changed_Segment
FROM #ScenarioScoring n
JOIN #TieSafeScoring t ON n.Analytical_Customer_ID = t.Analytical_Customer_ID
WHERE n.Scenario = 'MAIN_COMPOSITE';

-- Optional explanation within same main result set: 4 known split F values.
SELECT n.Frequency_Value, COUNT(*) AS Customers,
       MIN(n.F_Score) AS NTILE_Min_F, MAX(n.F_Score) AS NTILE_Max_F,
       MIN(t.F_Score) AS TieSafe_F
FROM #ScenarioScoring n
JOIN #TieSafeScoring t ON n.Analytical_Customer_ID = t.Analytical_Customer_ID
WHERE n.Scenario = 'MAIN_COMPOSITE'
GROUP BY n.Frequency_Value
HAVING MIN(n.F_Score) <> MAX(n.F_Score)
ORDER BY n.Frequency_Value;

DECLARE @ElapsedTieSafeMs int = DATEDIFF(millisecond, @StageStarted, SYSDATETIME());
RAISERROR('Stage 05 complete (tie-safe scoring): %d ms', 10, 1, @ElapsedTieSafeMs) WITH NOWAIT;
PRINT 'PASS: Robustness checks completed. Permanent data was not modified.';
PRINT 'Interpretation: scenario changes are assumption sensitivity, not observed churn.';
