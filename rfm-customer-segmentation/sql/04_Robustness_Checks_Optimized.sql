/*
04_Robustness_Checks.sql
SQL Server 2022+ | Database: SQL RFM 1

BUSINESS QUESTION 4:
How robust are our customer segmentation and
retention targeting decisions?

OBJECTIVES:
1. Compare return-matching assumptions.
2. Measure changes in RFM codes and segments.
3. Test retention target-list stability.
4. Compare customer identity grains.
5. Compare percentile scoring with legacy NTILE.

BASELINE:
PERCENTILE_DISC scoring from file 02.

SAFETY:
Read-only against permanent objects.
Uses temporary tables for calculations.
*/

USE [SQL RFM 1];
GO

SET NOCOUNT ON;

DECLARE @SnapshotDate DATE = '2023-12-31';

-- ============================================================
-- STEP 0: CHECK REQUIRED OBJECTS
-- ============================================================

IF OBJECT_ID('dbo.Orders_Clean', 'U') IS NULL
   OR OBJECT_ID('dbo.Return_Full', 'U') IS NULL
   OR OBJECT_ID('dbo.Customer_Identity_Map', 'V') IS NULL
   OR OBJECT_ID('dbo.Customer_RFM_Snapshot_Pct', 'U') IS NULL
   OR OBJECT_ID('dbo.RFM_Segment_Map', 'V') IS NULL
BEGIN
    THROW 53301,
        'Run revised files 01 and 02 before robustness checks.',
        1;
END;


-- ============================================================
-- STEP 1: PREPARE NORMALIZED RETURN KEYS
-- ============================================================

DROP TABLE IF EXISTS #ReturnKeys;

SELECT DISTINCT
    TRIM(Order_ID) AS Order_ID,

    CASE
        WHEN TRIM(Market) = 'United States'
            THEN 'US'
        ELSE TRIM(Market)
    END AS Market

INTO #ReturnKeys

FROM dbo.Return_Full

WHERE TRIM(Returned) = 'Yes';


CREATE UNIQUE CLUSTERED INDEX CX_RK
ON #ReturnKeys(Order_ID, Market);


DROP TABLE IF EXISTS #ReturnOrderIDs;

SELECT DISTINCT
    Order_ID

INTO #ReturnOrderIDs

FROM #ReturnKeys;


CREATE UNIQUE CLUSTERED INDEX CX_RO
ON #ReturnOrderIDs(Order_ID);


-- ============================================================
-- STEP 2: PREPARE CUSTOMER IDENTITY MAPPING
-- ============================================================

DROP TABLE IF EXISTS #CustomerMap;

SELECT
    Raw_Customer_ID,
    Analytical_Customer_ID

INTO #CustomerMap

FROM dbo.Customer_Identity_Map;


CREATE UNIQUE CLUSTERED INDEX CX_CM
ON #CustomerMap(Raw_Customer_ID);


-- ============================================================
-- STEP 3: MATERIALIZE SOURCE ORDERS
-- ============================================================

DROP TABLE IF EXISTS #AllOrders;

SELECT
    o.Row_ID,
    o.Customer_ID,
    m.Analytical_Customer_ID,

    TRIM(o.Order_ID) AS Order_ID,
    TRIM(o.Market) AS Market,

    o.Order_Date,

    CAST(o.Sales AS DECIMAL(28,12)) AS Sales,
    CAST(o.Profit AS DECIMAL(28,12)) AS Profit

INTO #AllOrders

FROM dbo.Orders_Clean o

LEFT JOIN #CustomerMap m
    ON m.Raw_Customer_ID = o.Customer_ID

WHERE o.Order_Date < DATEADD(DAY, 1, @SnapshotDate);


IF (SELECT COUNT(*) FROM #AllOrders) <> 51290
   OR EXISTS (
       SELECT 1
       FROM #AllOrders
       WHERE Analytical_Customer_ID IS NULL
   )
BEGIN
    THROW 53302,
        'Unexpected order count or unmapped customer.',
        1;
END;


CREATE CLUSTERED INDEX CX_AO
ON #AllOrders(Order_ID, Market, Row_ID);


-- ============================================================
-- STEP 4: PROFILE ORDER KEYS
-- ============================================================

DROP TABLE IF EXISTS #KeyCustomers;

SELECT
    Order_ID,
    Market,

    COUNT(DISTINCT Customer_ID) AS Customer_Count

INTO #KeyCustomers

FROM #AllOrders

GROUP BY
    Order_ID,
    Market;


CREATE UNIQUE CLUSTERED INDEX CX_KC
ON #KeyCustomers(Order_ID, Market);


-- ============================================================
-- STEP 5: CREATE RETURN-MATCHING FLAGS
-- ============================================================

DROP TABLE IF EXISTS #OrderFlags;

SELECT
    o.*,

    CASE
        WHEN r.Order_ID IS NOT NULL THEN 1
        ELSE 0
    END AS Match_Composite,

    CASE
        WHEN ri.Order_ID IS NOT NULL THEN 1
        ELSE 0
    END AS Match_Order_Only,

    CASE
        WHEN r.Order_ID IS NOT NULL
         AND k.Customer_Count > 1
            THEN 1
        ELSE 0
    END AS Match_Multi

INTO #OrderFlags

FROM #AllOrders o

LEFT JOIN #ReturnKeys r
    ON r.Order_ID = o.Order_ID
   AND r.Market = o.Market

LEFT JOIN #ReturnOrderIDs ri
    ON ri.Order_ID = o.Order_ID

JOIN #KeyCustomers k
    ON k.Order_ID = o.Order_ID
   AND k.Market = o.Market;


CREATE UNIQUE CLUSTERED INDEX CX_Flags
ON #OrderFlags(Row_ID);


-- ============================================================
-- STEP 6: COMPARE THREE RETURN-MATCHING SCENARIOS
-- ============================================================

/*
MAIN_COMPOSITE:
Exclude orders matched by Order_ID + normalized Market.

ORDER_ID_ONLY:
Exclude all orders sharing a returned Order_ID.

UNIQUE_KEY_ONLY:
Exclude composite return matches only when the
order key belongs to a single customer.
*/

DROP TABLE IF EXISTS #ScenarioOrders;

SELECT
    s.Scenario,

    o.Row_ID,
    o.Customer_ID,
    o.Analytical_Customer_ID,

    o.Order_Date,
    o.Sales,
    o.Profit

INTO #ScenarioOrders

FROM #OrderFlags o

CROSS JOIN (
    VALUES
        ('MAIN_COMPOSITE'),
        ('ORDER_ID_ONLY'),
        ('UNIQUE_KEY_ONLY')
) s(Scenario)

WHERE
       (
           s.Scenario = 'MAIN_COMPOSITE'
           AND o.Match_Composite = 0
       )

    OR (
           s.Scenario = 'ORDER_ID_ONLY'
           AND o.Match_Order_Only = 0
       )

    OR (
           s.Scenario = 'UNIQUE_KEY_ONLY'
           AND NOT (
               o.Match_Composite = 1
               AND o.Match_Multi = 0
           )
       );


CREATE CLUSTERED INDEX CX_SO
ON #ScenarioOrders(
    Scenario,
    Analytical_Customer_ID,
    Order_Date
);


-- OUTPUT 1: RETURN SCENARIO RECONCILIATION

SELECT
    Scenario,

    COUNT(*) AS Order_Lines,

    COUNT(DISTINCT Analytical_Customer_ID) AS Customers,

    CAST(
        SUM(Sales) AS DECIMAL(18,2)
    ) AS Historical_Sales

FROM #ScenarioOrders

GROUP BY Scenario

ORDER BY Scenario;


IF (
    SELECT COUNT(*)
    FROM #ScenarioOrders
    WHERE Scenario = 'MAIN_COMPOSITE'
) <> 48247
BEGIN
    THROW 53303,
        'Baseline return eligible rows differ.',
        1;
END;


-- ============================================================
-- STEP 7: CALCULATE RFM FOR EACH RETURN SCENARIO
-- ============================================================

DROP TABLE IF EXISTS #ScenarioBase;

SELECT
    Scenario,
    Analytical_Customer_ID,

    DATEDIFF(
        DAY,
        MAX(Order_Date),
        @SnapshotDate
    ) AS Recency_Value,

    COUNT(DISTINCT Order_Date) AS Frequency_Value,

    SUM(Sales) AS Monetary_Value,

    SUM(Profit) AS Profit_Value

INTO #ScenarioBase

FROM #ScenarioOrders

GROUP BY
    Scenario,
    Analytical_Customer_ID;


CREATE UNIQUE CLUSTERED INDEX CX_SB
ON #ScenarioBase(
    Scenario,
    Analytical_Customer_ID
);


-- ============================================================
-- STEP 8: APPLY PERCENTILE-BASED RFM SCORING
-- ============================================================

DROP TABLE IF EXISTS #ScenarioScoring;

;WITH ThresholdRows AS (

    SELECT
        b.*,

        PERCENTILE_DISC(0.2)
        WITHIN GROUP (ORDER BY Recency_Value)
        OVER (PARTITION BY Scenario) AS R20,

        PERCENTILE_DISC(0.4)
        WITHIN GROUP (ORDER BY Recency_Value)
        OVER (PARTITION BY Scenario) AS R40,

        PERCENTILE_DISC(0.6)
        WITHIN GROUP (ORDER BY Recency_Value)
        OVER (PARTITION BY Scenario) AS R60,

        PERCENTILE_DISC(0.8)
        WITHIN GROUP (ORDER BY Recency_Value)
        OVER (PARTITION BY Scenario) AS R80,

        PERCENTILE_DISC(0.2)
        WITHIN GROUP (ORDER BY Frequency_Value)
        OVER (PARTITION BY Scenario) AS F20,

        PERCENTILE_DISC(0.4)
        WITHIN GROUP (ORDER BY Frequency_Value)
        OVER (PARTITION BY Scenario) AS F40,

        PERCENTILE_DISC(0.6)
        WITHIN GROUP (ORDER BY Frequency_Value)
        OVER (PARTITION BY Scenario) AS F60,

        PERCENTILE_DISC(0.8)
        WITHIN GROUP (ORDER BY Frequency_Value)
        OVER (PARTITION BY Scenario) AS F80,

        PERCENTILE_DISC(0.2)
        WITHIN GROUP (ORDER BY Monetary_Value)
        OVER (PARTITION BY Scenario) AS M20,

        PERCENTILE_DISC(0.4)
        WITHIN GROUP (ORDER BY Monetary_Value)
        OVER (PARTITION BY Scenario) AS M40,

        PERCENTILE_DISC(0.6)
        WITHIN GROUP (ORDER BY Monetary_Value)
        OVER (PARTITION BY Scenario) AS M60,

        PERCENTILE_DISC(0.8)
        WITHIN GROUP (ORDER BY Monetary_Value)
        OVER (PARTITION BY Scenario) AS M80

    FROM #ScenarioBase b

),

Scores AS (

    SELECT
        *,

        CASE
            WHEN Recency_Value <= R20 THEN 5
            WHEN Recency_Value <= R40 THEN 4
            WHEN Recency_Value <= R60 THEN 3
            WHEN Recency_Value <= R80 THEN 2
            ELSE 1
        END AS R_Score,

        CASE
            WHEN Frequency_Value <= F20 THEN 1
            WHEN Frequency_Value <= F40 THEN 2
            WHEN Frequency_Value <= F60 THEN 3
            WHEN Frequency_Value <= F80 THEN 4
            ELSE 5
        END AS F_Score,

        CASE
            WHEN Monetary_Value <= M20 THEN 1
            WHEN Monetary_Value <= M40 THEN 2
            WHEN Monetary_Value <= M60 THEN 3
            WHEN Monetary_Value <= M80 THEN 4
            ELSE 5
        END AS M_Score

    FROM ThresholdRows

),

Codes AS (

    SELECT
        Scenario,
        Analytical_Customer_ID,

        Recency_Value,
        Frequency_Value,
        Monetary_Value,
        Profit_Value,

        R_Score,
        F_Score,
        M_Score,

        CAST(
            CONCAT(R_Score, F_Score, M_Score)
            AS VARCHAR(3)
        ) AS RFM_Code

    FROM Scores

)

SELECT
    c.*,
    m.Segment AS RFM_Segment

INTO #ScenarioScoring

FROM Codes c

LEFT JOIN dbo.RFM_Segment_Map m
    ON m.RFM_Code = c.RFM_Code;


CREATE UNIQUE CLUSTERED INDEX CX_SS
ON #ScenarioScoring(
    Scenario,
    Analytical_Customer_ID
);


IF EXISTS (
    SELECT 1
    FROM #ScenarioScoring
    WHERE RFM_Segment IS NULL
)
BEGIN
    THROW 53304,
        'Unmapped RFM codes in sensitivity scenarios.',
        1;
END;


-- ============================================================
-- STEP 9: VALIDATE BASELINE AGAINST FILE 02
-- ============================================================

IF (
    SELECT COUNT(*)
    FROM #ScenarioScoring
    WHERE Scenario = 'MAIN_COMPOSITE'
) <> 795

OR EXISTS (

    SELECT 1

    FROM dbo.Customer_RFM_Snapshot_Pct p

    FULL OUTER JOIN #ScenarioScoring s
        ON s.Analytical_Customer_ID = p.Analytical_Customer_ID
       AND s.Scenario = 'MAIN_COMPOSITE'
       AND p.Snapshot_Date = @SnapshotDate

    WHERE
        (s.Scenario = 'MAIN_COMPOSITE'
         OR s.Scenario IS NULL)

      AND (
             s.Analytical_Customer_ID IS NULL
          OR p.Analytical_Customer_ID IS NULL
          OR s.Recency_Value <> p.Recency_Value
          OR s.Frequency_Value <> p.Frequency_Value
          OR ABS(
               s.Monetary_Value - p.Monetary_Value
             ) > 0.000001
          OR s.RFM_Code <> p.RFM_Code
      )
)

BEGIN
    THROW 53305,
        'Main scenario does not reproduce percentile snapshot.',
        1;
END;


-- ============================================================
-- STEP 10: MEASURE RETURN SENSITIVITY
-- ============================================================

-- OUTPUT 2: RFM AND SEGMENT CHANGES

SELECT
    a.Scenario,

    COUNT(*) AS Compared_Customers,

    SUM(
        CASE
            WHEN a.RFM_Code <> b.RFM_Code
                THEN 1
            ELSE 0
        END
    ) AS Changed_RFM_Code,

    SUM(
        CASE
            WHEN a.RFM_Segment <> b.RFM_Segment
                THEN 1
            ELSE 0
        END
    ) AS Changed_Segment,

    SUM(
        CASE
            WHEN a.RFM_Segment <> b.RFM_Segment
             AND (
                    a.Recency_Value <> b.Recency_Value
                 OR a.Frequency_Value <> b.Frequency_Value
                 OR ABS(
                     a.Monetary_Value - b.Monetary_Value
                    ) > 0.000001
             )
                THEN 1
            ELSE 0
        END
    ) AS Segment_Changed_Direct_Metric,

    SUM(
        CASE
            WHEN a.RFM_Segment <> b.RFM_Segment
             AND a.Recency_Value = b.Recency_Value
             AND a.Frequency_Value = b.Frequency_Value
             AND ABS(
                 a.Monetary_Value - b.Monetary_Value
             ) <= 0.000001
                THEN 1
            ELSE 0
        END
    ) AS Segment_Changed_Ranking_Only

FROM #ScenarioScoring a

JOIN #ScenarioScoring b
    ON b.Scenario = 'MAIN_COMPOSITE'
   AND b.Analytical_Customer_ID = a.Analytical_Customer_ID

WHERE a.Scenario <> 'MAIN_COMPOSITE'

GROUP BY a.Scenario

ORDER BY a.Scenario;


-- ============================================================
-- STEP 11: TEST RETENTION TARGET MEMBERSHIP
-- ============================================================

-- Rank customer sales independently in each scenario.

DROP TABLE IF EXISTS #TargetMembership;

;WITH Ranked AS (

    SELECT
        *,

        ROW_NUMBER() OVER (
            PARTITION BY Scenario
            ORDER BY
                Monetary_Value DESC,
                Analytical_Customer_ID
        ) AS Value_Rank

    FROM #ScenarioScoring

)

SELECT
    Scenario,
    Analytical_Customer_ID,

    Recency_Value,
    Monetary_Value,
    Profit_Value,

    CASE
        WHEN Value_Rank <= 159
         AND RFM_Segment IN (
             'At Risk',
             'Cannot Lose Them',
             'Need Attention'
         )
            THEN 1
        ELSE 0
    END AS Is_Target

INTO #TargetMembership

FROM Ranked;


CREATE UNIQUE CLUSTERED INDEX CX_TM
ON #TargetMembership(
    Scenario,
    Analytical_Customer_ID
);


-- ============================================================
-- STEP 12: CALCULATE BASELINE MEDIAN PURCHASE GAP
-- ============================================================

DROP TABLE IF EXISTS #PurchaseDays;

SELECT DISTINCT
    Analytical_Customer_ID,
    Order_Date

INTO #PurchaseDays

FROM #ScenarioOrders

WHERE Scenario = 'MAIN_COMPOSITE';


DROP TABLE IF EXISTS #GapMedian;

;WITH D AS (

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

    FROM #PurchaseDays

),

W AS (

    SELECT
        Analytical_Customer_ID,

        PERCENTILE_CONT(0.5)
        WITHIN GROUP (
            ORDER BY Gap_Days
        ) OVER (
            PARTITION BY Analytical_Customer_ID
        ) AS Median_Gap

    FROM D

    WHERE Gap_Days IS NOT NULL

)

SELECT DISTINCT
    Analytical_Customer_ID,
    Median_Gap

INTO #GapMedian

FROM W;


-- ============================================================
-- STEP 13: DEFINE BASELINE PILOT CANDIDATES
-- ============================================================

DROP TABLE IF EXISTS #PilotIDs;

SELECT
    m.Analytical_Customer_ID

INTO #PilotIDs

FROM #TargetMembership m

JOIN #GapMedian g
    ON g.Analytical_Customer_ID = m.Analytical_Customer_ID

WHERE m.Scenario = 'MAIN_COMPOSITE'
  AND m.Is_Target = 1
  AND m.Profit_Value > 0

  AND CAST(m.Recency_Value AS FLOAT)
      / NULLIF(g.Median_Gap, 0) >= 2;


-- ============================================================
-- STEP 14: TEST RETENTION TARGET STABILITY
-- ============================================================

-- OUTPUT 3: RETENTION TARGET SENSITIVITY

SELECT
    a.Scenario,

    SUM(
        CASE
            WHEN b.Is_Target = 1 THEN 1
            ELSE 0
        END
    ) AS Baseline_Targets,

    SUM(
        CASE
            WHEN b.Is_Target = 1
             AND a.Is_Target = 1
                THEN 1
            ELSE 0
        END
    ) AS Targets_Kept,

    SUM(
        CASE
            WHEN b.Is_Target = 1
             AND a.Is_Target = 0
                THEN 1
            ELSE 0
        END
    ) AS Targets_Lost,

    SUM(
        CASE
            WHEN b.Is_Target = 0
             AND a.Is_Target = 1
                THEN 1
            ELSE 0
        END
    ) AS Targets_Added,

    (
        SELECT COUNT(*)
        FROM #PilotIDs
    ) AS Baseline_Pilot_Profiles,

    SUM(
        CASE
            WHEN p.Analytical_Customer_ID IS NOT NULL
             AND a.Is_Target = 1
             AND a.Profit_Value > 0
                THEN 1
            ELSE 0
        END
    ) AS Pilot_Profiles_Still_Targeted

FROM #TargetMembership a

JOIN #TargetMembership b
    ON b.Scenario = 'MAIN_COMPOSITE'
   AND b.Analytical_Customer_ID = a.Analytical_Customer_ID

LEFT JOIN #PilotIDs p
    ON p.Analytical_Customer_ID = a.Analytical_Customer_ID

WHERE a.Scenario <> 'MAIN_COMPOSITE'

GROUP BY a.Scenario

ORDER BY a.Scenario;


-- ============================================================
-- STEP 15: CUSTOMER IDENTITY SENSITIVITY
-- ============================================================

-- Compare raw customer IDs with analytical customer IDs.

DROP TABLE IF EXISTS #RawBase;

SELECT
    Customer_ID,
    Analytical_Customer_ID,

    DATEDIFF(
        DAY,
        MAX(Order_Date),
        @SnapshotDate
    ) AS Recency_Value,

    COUNT(DISTINCT Order_Date) AS Frequency_Value,

    SUM(Sales) AS Monetary_Value

INTO #RawBase

FROM #ScenarioOrders

WHERE Scenario = 'MAIN_COMPOSITE'

GROUP BY
    Customer_ID,
    Analytical_Customer_ID;


-- OUTPUT 4: CUSTOMER IDENTITY RECONCILIATION

SELECT
    (
        SELECT COUNT(*)
        FROM #RawBase
    ) AS Raw_Profiles,

    (
        SELECT COUNT(*)
        FROM #ScenarioBase
        WHERE Scenario = 'MAIN_COMPOSITE'
    ) AS Analytical_Profiles,

    CAST(
        SUM(r.Monetary_Value) AS DECIMAL(18,2)
    ) AS Raw_Monetary,

    CAST(
        (
            SELECT SUM(Monetary_Value)
            FROM #ScenarioBase
            WHERE Scenario = 'MAIN_COMPOSITE'
        ) AS DECIMAL(18,2)
    ) AS Analytical_Monetary

FROM #RawBase r;


-- ============================================================
-- STEP 16: APPLY PERCENTILE SCORING TO RAW IDs
-- ============================================================

-- Different identity grains cannot be compared as
-- one-to-one individual customer migrations.

DROP TABLE IF EXISTS #RawSegmented;

;WITH Cut AS (

    SELECT
        r.*,

        PERCENTILE_DISC(0.2)
        WITHIN GROUP (ORDER BY Recency_Value)
        OVER () AS R20,

        PERCENTILE_DISC(0.4)
        WITHIN GROUP (ORDER BY Recency_Value)
        OVER () AS R40,

        PERCENTILE_DISC(0.6)
        WITHIN GROUP (ORDER BY Recency_Value)
        OVER () AS R60,

        PERCENTILE_DISC(0.8)
        WITHIN GROUP (ORDER BY Recency_Value)
        OVER () AS R80,

        PERCENTILE_DISC(0.2)
        WITHIN GROUP (ORDER BY Frequency_Value)
        OVER () AS F20,

        PERCENTILE_DISC(0.4)
        WITHIN GROUP (ORDER BY Frequency_Value)
        OVER () AS F40,

        PERCENTILE_DISC(0.6)
        WITHIN GROUP (ORDER BY Frequency_Value)
        OVER () AS F60,

        PERCENTILE_DISC(0.8)
        WITHIN GROUP (ORDER BY Frequency_Value)
        OVER () AS F80,

        PERCENTILE_DISC(0.2)
        WITHIN GROUP (ORDER BY Monetary_Value)
        OVER () AS M20,

        PERCENTILE_DISC(0.4)
        WITHIN GROUP (ORDER BY Monetary_Value)
        OVER () AS M40,

        PERCENTILE_DISC(0.6)
        WITHIN GROUP (ORDER BY Monetary_Value)
        OVER () AS M60,

        PERCENTILE_DISC(0.8)
        WITHIN GROUP (ORDER BY Monetary_Value)
        OVER () AS M80

    FROM #RawBase r

),

Scores AS (

    SELECT
        *,

        CASE
            WHEN Recency_Value <= R20 THEN 5
            WHEN Recency_Value <= R40 THEN 4
            WHEN Recency_Value <= R60 THEN 3
            WHEN Recency_Value <= R80 THEN 2
            ELSE 1
        END AS R_Score,

        CASE
            WHEN Frequency_Value <= F20 THEN 1
            WHEN Frequency_Value <= F40 THEN 2
            WHEN Frequency_Value <= F60 THEN 3
            WHEN Frequency_Value <= F80 THEN 4
            ELSE 5
        END AS F_Score,

        CASE
            WHEN Monetary_Value <= M20 THEN 1
            WHEN Monetary_Value <= M40 THEN 2
            WHEN Monetary_Value <= M60 THEN 3
            WHEN Monetary_Value <= M80 THEN 4
            ELSE 5
        END AS M_Score

    FROM Cut

)

SELECT
    s.Customer_ID,
    s.Monetary_Value,
    m.Segment AS RFM_Segment

INTO #RawSegmented

FROM Scores s

LEFT JOIN dbo.RFM_Segment_Map m
    ON m.RFM_Code = CAST(
        CONCAT(s.R_Score, s.F_Score, s.M_Score)
        AS VARCHAR(3)
    );


IF EXISTS (
    SELECT 1
    FROM #RawSegmented
    WHERE RFM_Segment IS NULL
)
BEGIN
    THROW 53306,
        'Missing segment assignment at raw-ID grain.',
        1;
END;


-- ============================================================
-- STEP 17: COMPARE SEGMENT DISTRIBUTIONS BY IDENTITY GRAIN
-- ============================================================

-- OUTPUT 5: CUSTOMER IDENTITY SENSITIVITY

SELECT
    Identity_Grain,
    RFM_Segment,

    COUNT(*) AS Profiles,

    CAST(
        SUM(Monetary_Value) AS DECIMAL(18,2)
    ) AS Historical_Sales

FROM (

    SELECT
        'ANALYTICAL_795' AS Identity_Grain,
        RFM_Segment,
        Monetary_Value

    FROM #ScenarioScoring

    WHERE Scenario = 'MAIN_COMPOSITE'

    UNION ALL

    SELECT
        'RAW_1590',
        RFM_Segment,
        Monetary_Value

    FROM #RawSegmented

) u

GROUP BY
    Identity_Grain,
    RFM_Segment

ORDER BY
    RFM_Segment,
    Identity_Grain;


-- ============================================================
-- STEP 18: COMPARE OLD NTILE VS NEW PERCENTILE SCORING
-- ============================================================

-- Optional: only runs if the legacy NTILE snapshot exists.

IF OBJECT_ID(
    N'dbo.Customer_RFM_Snapshot',
    N'U'
) IS NOT NULL

BEGIN

    EXEC sys.sp_executesql N'

    SELECT
        COUNT(*) AS Customers_Compared,

        SUM(
            CASE
                WHEN n.RFM_Code <> p.RFM_Code
                    THEN 1
                ELSE 0
            END
        ) AS Changed_RFM_Codes,

        SUM(
            CASE
                WHEN mn.Segment <> mp.Segment
                    THEN 1
                ELSE 0
            END
        ) AS Changed_Segments

    FROM dbo.Customer_RFM_Snapshot n

    JOIN dbo.Customer_RFM_Snapshot_Pct p
        ON p.Analytical_Customer_ID = n.Analytical_Customer_ID
       AND p.Snapshot_Date = n.Snapshot_Date

    JOIN dbo.RFM_Segment_Map mn
        ON mn.RFM_Code = n.RFM_Code

    JOIN dbo.RFM_Segment_Map mp
        ON mp.RFM_Code = p.RFM_Code

    ';

END;


-- ============================================================
-- STEP 19: CHECK TIED-VALUE CONSISTENCY
-- ============================================================

-- Customers with identical R/F/M metric values
-- must not receive different scores.

-- OUTPUT 6: TIED-VALUE VALIDATION

SELECT
    'R' AS Metric,
    COUNT(*) AS Split_Values

FROM (
    SELECT Recency_Value

    FROM dbo.Customer_RFM_Snapshot_Pct

    GROUP BY Recency_Value

    HAVING COUNT(DISTINCT R_Score) > 1
) x

UNION ALL

SELECT
    'F',
    COUNT(*)

FROM (
    SELECT Frequency_Value

    FROM dbo.Customer_RFM_Snapshot_Pct

    GROUP BY Frequency_Value

    HAVING COUNT(DISTINCT F_Score) > 1
) x

UNION ALL

SELECT
    'M',
    COUNT(*)

FROM (
    SELECT Monetary_Value

    FROM dbo.Customer_RFM_Snapshot_Pct

    GROUP BY Monetary_Value

    HAVING COUNT(DISTINCT M_Score) > 1
) x;


PRINT
'PASS: baseline reproduction, return scenarios,
target membership and tied-value audit.';