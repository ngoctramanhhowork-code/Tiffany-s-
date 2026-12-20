/*
01_Data_Preparation.sql | SQL Server 2022+ | [SQL RFM 1]

PURPOSE / BUSINESS RELEVANCE
Establish a defensible transaction base before customer segmentation. Incorrect
return attribution, duplicated order lines or inconsistent customer identities
would distort the value and engagement attributed to each customer.

INPUTS: dbo.Orders_Full_Staging, dbo.Return_Full, dbo.segment_scores.
OUTPUTS: dbo.Orders_Clean (table), dbo.Return_Matching_Audit,
dbo.New_Orders and dbo.Customer_Identity_Map (views), plus quality reports.
DEPENDENCIES: Import the three source tables first; run this file before 02.

KEY ASSUMPTIONS / LIMITATIONS
- 2023-12-31 baseline and fixed record-count expectations apply to this sample.
- An inferred, name-based two-ID pattern is NOT independently verified identity.
- Order_ID + normalized Market identifies return matches, not exact refund lines.
- Invalid shipping dates are flagged and preserved as raw text, not invented.
- @RefreshExistingViews = 0 protects existing view definitions; updating them
  intentionally requires a follow-up regression check against downstream results.
- Run the complete script in one SSMS session. This is not a CSV import script.
*/

USE [SQL RFM 1];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

-- Set to 1 ONLY when you intentionally want to replace the three view
-- definitions below. Default 0 protects the previously validated project.
DECLARE @RefreshExistingViews bit = 0;

-- ============================================================================
-- 00. SOURCE & SCHEMA CHECKS (fail fast; no destructive commands)
-- ============================================================================
-- Staging retains the original transaction fields needed for reliable
-- conversion, row-level auditing and sales reconciliation.
IF OBJECT_ID(N'dbo.Orders_Full_Staging', N'U') IS NULL
    THROW 52001, 'Missing dbo.Orders_Full_Staging. Import the staging CSV first.', 1;
-- Without return references, sales attributed to customers could include
-- transactions that the chosen baseline considers returned.
IF OBJECT_ID(N'dbo.Return_Full', N'U') IS NULL
    THROW 52002, 'Missing dbo.Return_Full. Import the returns CSV first.', 1;
-- Without segment labels, RFM codes cannot be converted into the shared
-- business categories used in subsequent targeting analysis.
IF OBJECT_ID(N'dbo.segment_scores', N'U') IS NULL
    THROW 52003, 'Missing dbo.segment_scores. Import the segment CSV first.', 1;

-- Fixed source counts are regression gates for this portfolio dataset, not
-- universal import rules. They expose accidental truncation or wrong CSVs.
IF (SELECT COUNT_BIG(*) FROM dbo.Orders_Full_Staging) <> 51290
    THROW 52004, 'Staging row count differs from the validated 51,290-row input.', 1;
IF (SELECT COUNT_BIG(*) FROM dbo.Return_Full) <> 1173
    THROW 52005, 'Return row count differs from the validated 1,173-row input.', 1;

-- The main order/financial/date fields must be convertible. A shipping-date
-- exception is EXPECTED (14 invalid dates), so Ship_Date is not rejected here.
-- Only analytically required identifiers, dates and measures are mandatory.
-- Bad shipping dates do not alter purchase recency; retain their raw values
-- and flag them rather than fabricating shipment dates.
IF EXISTS (
    SELECT 1 FROM dbo.Orders_Full_Staging s
    WHERE TRY_CONVERT(int, s.Row_ID) IS NULL
       OR NULLIF(TRIM(s.Order_ID), N'') IS NULL
       OR NULLIF(TRIM(s.Customer_ID), N'') IS NULL
       OR NULLIF(TRIM(s.Customer_Name), N'') IS NULL
       OR NULLIF(TRIM(s.Market), N'') IS NULL
       OR TRY_CONVERT(date, s.Order_Date, 101) IS NULL
       OR TRY_CONVERT(decimal(28,12), s.Sales) IS NULL
       OR TRY_CONVERT(int, s.Quantity) IS NULL
       OR TRY_CONVERT(decimal(28,12), s.Discount) IS NULL
       OR TRY_CONVERT(decimal(28,12), s.Profit) IS NULL
       OR TRY_CONVERT(decimal(28,12), s.Shipping_Cost) IS NULL
)
    THROW 52006, 'Staging contains invalid mandatory values; review before building.', 1;
IF (SELECT COUNT_BIG(*) FROM dbo.Orders_Full_Staging) <>
   (SELECT COUNT_BIG(DISTINCT TRY_CONVERT(int, Row_ID)) FROM dbo.Orders_Full_Staging)
    THROW 52007, 'Staging Row_ID values are not unique.', 1;

-- Reject unexpected customer ID patterns before constructing a canonical ID.
-- The inferred identity rule depends on a specific ID format and paired
-- number pattern. Rejecting unexpected formats prevents silent misgrouping.
IF EXISTS (
    SELECT 1 FROM dbo.Orders_Full_Staging s
    WHERE CHARINDEX('-', s.Customer_ID) <= 1
       OR TRY_CONVERT(int, SUBSTRING(s.Customer_ID,
           CHARINDEX('-', s.Customer_ID) + 1, LEN(s.Customer_ID))) IS NULL
)
    THROW 52008, 'Unexpected Customer_ID pattern in staging.', 1;

-- ============================================================================
-- 01. CLEAN ORDERS TABLE (create only when absent)
-- ============================================================================
-- Convert source text into typed analytical measures once. Retain one row
-- per product/order line; duplicate lines would inflate customer Monetary.
-- The create-only policy avoids overwriting previously reviewed data.
IF OBJECT_ID(N'dbo.Orders_Clean', N'U') IS NULL
BEGIN
    SELECT
        TRY_CONVERT(int, s.Row_ID) AS Row_ID,
        s.Order_ID,
        TRY_CONVERT(date, s.Order_Date, 101) AS Order_Date,
        TRY_CONVERT(date, s.Ship_Date, 101) AS Ship_Date,
        s.Ship_Date AS Ship_Date_Raw,
        CASE
            WHEN NULLIF(TRIM(s.Ship_Date), N'') IS NULL THEN 'MISSING_DATE'
            WHEN TRY_CONVERT(date, s.Ship_Date, 101) IS NULL THEN 'INVALID_DATE'
            ELSE 'VALID'
        END AS Ship_Date_Quality_Flag,
        s.Ship_Mode, s.Customer_ID, s.Customer_Name, s.Segment,
        s.City, s.State, s.Country, s.Postal_Code,
        s.Market, s.Region, s.Product_ID, s.Category,
        s.Sub_Category, s.Product_Name,
        TRY_CONVERT(decimal(28,12), s.Sales) AS Sales,
        TRY_CONVERT(int, s.Quantity) AS Quantity,
        TRY_CONVERT(decimal(28,12), s.Discount) AS Discount,
        TRY_CONVERT(decimal(28,12), s.Profit) AS Profit,
        TRY_CONVERT(decimal(28,12), s.Shipping_Cost) AS Shipping_Cost,
        s.Order_Priority
    INTO dbo.Orders_Clean
    FROM dbo.Orders_Full_Staging AS s;

    PRINT 'Created dbo.Orders_Clean.';
END
ELSE PRINT 'Keeping existing dbo.Orders_Clean (no overwrite).';

IF (SELECT COUNT_BIG(*) FROM dbo.Orders_Clean) <> 51290
    THROW 52009, 'Orders_Clean row count is not 51,290.', 1;
IF (SELECT COUNT_BIG(*) FROM dbo.Orders_Clean) <>
   (SELECT COUNT_BIG(DISTINCT Row_ID) FROM dbo.Orders_Clean)
    THROW 52010, 'Orders_Clean Row_ID is not unique.', 1;
IF EXISTS (SELECT 1 FROM dbo.Orders_Clean WHERE Row_ID IS NULL OR
    Order_Date IS NULL OR Sales IS NULL OR Customer_ID IS NULL)
    THROW 52011, 'Orders_Clean is missing required analytical fields.', 1;

-- One concise quality report; preserving invalid dates is intentional.
-- Surface the ship-date exception in an audit output, even though RFM uses
-- Order_Date. A flagged NULL is more defensible than a guessed shipment date.
SELECT COUNT_BIG(*) AS Clean_Rows,
       COUNT_BIG(DISTINCT Row_ID) AS Unique_Row_IDs,
       SUM(CASE WHEN Ship_Date_Quality_Flag = 'INVALID_DATE' THEN 1 ELSE 0 END)
           AS Invalid_Ship_Dates,
       SUM(CASE WHEN Ship_Date_Quality_Flag = 'MISSING_DATE' THEN 1 ELSE 0 END)
           AS Missing_Ship_Dates
FROM dbo.Orders_Clean;

-- ============================================================================
-- 02. CUSTOMER IDENTITY: validate the dataset-specific two-ID pairing rule
-- ============================================================================
-- This dataset presents two raw IDs per name, with identical prefixes and
-- suffixes 10,000 apart. Validate the pattern before inferring a shared ID.
-- Pattern consistency is not proof that same-named people are one customer.
;WITH ID_Profile AS (
    SELECT DISTINCT s.Customer_Name, s.Customer_ID,
        LEFT(s.Customer_ID, CHARINDEX('-',s.Customer_ID)-1) AS Prefix,
        TRY_CONVERT(int, SUBSTRING(s.Customer_ID,
            CHARINDEX('-',s.Customer_ID)+1, LEN(s.Customer_ID))) AS ID_Num
    FROM dbo.Orders_Clean s
), Name_Profile AS (
    SELECT Customer_Name, COUNT(*) AS Raw_IDs,
           COUNT(DISTINCT Prefix) AS Prefixes,
           MIN(ID_Num) AS Min_ID, MAX(ID_Num) AS Max_ID
    FROM ID_Profile GROUP BY Customer_Name
)
SELECT COUNT(*) AS Names_Checked,
       SUM(CASE WHEN Raw_IDs = 2 AND Prefixes = 1 AND Max_ID-Min_ID = 10000
                THEN 1 ELSE 0 END) AS Consistent_Pairs,
       SUM(CASE WHEN Raw_IDs <> 2 OR Prefixes <> 1 OR
                     Max_ID-Min_ID <> 10000 OR Min_ID IS NULL
                THEN 1 ELSE 0 END) AS Unexpected_Pairs
INTO #PairCheck
FROM Name_Profile;

IF EXISTS (SELECT 1 FROM #PairCheck WHERE Names_Checked <> 795 OR
                                    Consistent_Pairs <> 795 OR Unexpected_Pairs <> 0)
    THROW 52012, 'Customer ID pairing differs from the verified dataset pattern.', 1;
SELECT * FROM #PairCheck;
DROP TABLE #PairCheck;

-- ============================================================================
-- 03. MANAGED VIEW DEFINITIONS
--     sp_executesql allows CREATE OR ALTER VIEW in its own DDL batch.
--     Existing views are left untouched by default.
-- ============================================================================
-- Assign return status before filtering revenue. A matching Order_ID in a
-- different market should not automatically remove an unrelated purchase;
-- shared (Order_ID, Market) keys are audited rather than silently ignored.
IF OBJECT_ID(N'dbo.Return_Matching_Audit', N'V') IS NULL OR @RefreshExistingViews = 1
BEGIN
    EXEC sys.sp_executesql N'CREATE OR ALTER VIEW dbo.Return_Matching_Audit
AS
WITH Return_Keys AS (
    SELECT DISTINCT
        TRIM(r.Order_ID) AS Order_ID,
        CASE WHEN TRIM(r.Market) = ''United States'' THEN ''US''
             ELSE TRIM(r.Market) END AS Market
    FROM dbo.Return_Full r
    WHERE TRIM(r.Returned) = ''Yes''
), Return_Order_IDs AS (
    SELECT DISTINCT Order_ID FROM Return_Keys
), Order_Key_Profile AS (
    SELECT TRIM(Order_ID) AS Order_ID, TRIM(Market) AS Market,
           COUNT(DISTINCT Customer_ID) AS Customer_Count
    FROM dbo.Orders_Clean
    GROUP BY TRIM(Order_ID), TRIM(Market)
)
SELECT o.Row_ID, o.Order_ID, o.Customer_ID, o.Order_Date, o.Market, o.Sales,
       CASE WHEN r.Order_ID IS NOT NULL AND p.Customer_Count > 1
                 THEN ''RETURN_MATCH_MULTI_CUSTOMER''
            WHEN r.Order_ID IS NOT NULL THEN ''RETURN_MATCH_UNIQUE''
            WHEN ri.Order_ID IS NOT NULL THEN ''CROSS_MARKET_COLLISION''
            ELSE ''NO_RETURN_MATCH'' END AS Return_Status
FROM dbo.Orders_Clean o
LEFT JOIN Return_Keys r
  ON r.Order_ID = TRIM(o.Order_ID) AND r.Market = TRIM(o.Market)
LEFT JOIN Order_Key_Profile p
  ON p.Order_ID = TRIM(o.Order_ID) AND p.Market = TRIM(o.Market)
LEFT JOIN Return_Order_IDs ri ON ri.Order_ID = TRIM(o.Order_ID)';
    PRINT 'Created/refreshed dbo.Return_Matching_Audit.';
END
ELSE PRINT 'Keeping existing dbo.Return_Matching_Audit.';

-- Define the eligible sales base used by every downstream RFM calculation.
-- Cross-market collisions remain eligible; composite-matched return keys
-- are excluded under the chosen baseline, including ambiguous shared keys.
IF OBJECT_ID(N'dbo.New_Orders', N'V') IS NULL OR @RefreshExistingViews = 1
BEGIN
    EXEC sys.sp_executesql N'CREATE OR ALTER VIEW dbo.New_Orders
AS
SELECT o.*
FROM dbo.Orders_Clean o
JOIN dbo.Return_Matching_Audit a ON a.Row_ID = o.Row_ID
WHERE a.Return_Status IN (''NO_RETURN_MATCH'', ''CROSS_MARKET_COLLISION'')';
    PRINT 'Created/refreshed dbo.New_Orders.';
END
ELSE PRINT 'Keeping existing dbo.New_Orders.';

-- Standardize the ANALYTICAL grouping key while preserving raw IDs for audit.
-- This enables purchase history from paired source IDs to be rolled up once;
-- identity inference should be revisited before live customer activation.
IF OBJECT_ID(N'dbo.Customer_Identity_Map', N'V') IS NULL OR @RefreshExistingViews = 1
BEGIN
    EXEC sys.sp_executesql N'CREATE OR ALTER VIEW dbo.Customer_Identity_Map
AS
WITH Profile AS (
    SELECT DISTINCT o.Customer_ID, o.Customer_Name,
        LEFT(o.Customer_ID, CHARINDEX(''-'',o.Customer_ID)-1) AS ID_Prefix,
        TRY_CONVERT(int, SUBSTRING(o.Customer_ID,
            CHARINDEX(''-'',o.Customer_ID)+1, LEN(o.Customer_ID))) AS ID_Number
    FROM dbo.Orders_Clean o
    WHERE CHARINDEX(''-'',o.Customer_ID) > 1
), Canonical AS (
    SELECT Customer_Name, MIN(ID_Number) AS Canonical_Number
    FROM Profile GROUP BY Customer_Name
)
SELECT p.Customer_ID AS Raw_Customer_ID, p.Customer_Name,
       CONCAT(p.ID_Prefix, ''-'', c.Canonical_Number) AS Analytical_Customer_ID
FROM Profile p
JOIN Canonical c ON c.Customer_Name = p.Customer_Name';
    PRINT 'Created/refreshed dbo.Customer_Identity_Map.';
END
ELSE PRINT 'Keeping existing dbo.Customer_Identity_Map.';


-- ============================================================================
-- 04. FINAL GATES: verify outputs without recomputing the RFM snapshot
-- ============================================================================
-- Materialize the audit ONCE: repeated nested-view calls are expensive.
-- Confirm that return classification preserves every source line exactly
-- once before calculating eligible sales or making marketing decisions.
SELECT Row_ID, Return_Status
INTO #AuditOnce
FROM dbo.Return_Matching_Audit;

IF (SELECT COUNT_BIG(*) FROM #AuditOnce) <> 51290
    THROW 52013, 'Audit view failed to preserve 51,290 order lines.', 1;
IF (SELECT COUNT_BIG(DISTINCT Row_ID) FROM #AuditOnce) <> 51290
    THROW 52014, 'Audit view duplicated order lines.', 1;

-- Return statuses explain exactly what was excluded and why. The 7
-- cross-market collisions stay in the baseline; 108 ambiguous matched
-- lines are excluded but later tested in robustness scenarios.
SELECT Return_Status, COUNT(*) AS Order_Lines
FROM #AuditOnce GROUP BY Return_Status ORDER BY Return_Status;

IF (SELECT COUNT(*) FROM #AuditOnce
    WHERE Return_Status IN ('RETURN_MATCH_UNIQUE','RETURN_MATCH_MULTI_CUSTOMER')) <> 3043
    THROW 52015, 'Composite return match count is not 3,043.', 1;
IF (SELECT COUNT(*) FROM #AuditOnce
    WHERE Return_Status = 'RETURN_MATCH_MULTI_CUSTOMER') <> 108
    THROW 52016, 'Multi-customer matched line count is not 108.', 1;
IF (SELECT COUNT(*) FROM #AuditOnce
    WHERE Return_Status = 'CROSS_MARKET_COLLISION') <> 7
    THROW 52017, 'Cross-market collision count is not 7.', 1;
DROP TABLE #AuditOnce;

-- Materialize the identity mapping ONCE, and check two directions.
-- Verify mapping uniqueness in both directions so one order line cannot
-- be duplicated by a join and a name is not mapped to conflicting IDs.
SELECT Raw_Customer_ID, Customer_Name, Analytical_Customer_ID
INTO #IdentityOnce FROM dbo.Customer_Identity_Map;
IF (SELECT COUNT(*) FROM #IdentityOnce) <> 1590
    THROW 52018, 'Identity map does not contain 1,590 raw ID mappings.', 1;
IF (SELECT COUNT(DISTINCT Analytical_Customer_ID) FROM #IdentityOnce) <> 795
    THROW 52019, 'Identity map does not resolve to 795 analytical customers.', 1;
IF EXISTS (SELECT 1 FROM #IdentityOnce GROUP BY Raw_Customer_ID HAVING COUNT(*) <> 1)
    THROW 52020, 'A raw customer ID maps to more than one row.', 1;
IF EXISTS (SELECT 1 FROM #IdentityOnce GROUP BY Analytical_Customer_ID
           HAVING COUNT(DISTINCT Customer_Name) <> 1)
    THROW 52021, 'An analytical ID belongs to more than one customer name.', 1;
IF EXISTS (SELECT 1 FROM #IdentityOnce GROUP BY Customer_Name
           HAVING COUNT(DISTINCT Analytical_Customer_ID) <> 1)
    THROW 52022, 'A customer name has multiple analytical IDs.', 1;
SELECT COUNT(*) AS Raw_ID_Mappings,
       COUNT(DISTINCT Analytical_Customer_ID) AS Analytical_Customers
FROM #IdentityOnce;
DROP TABLE #IdentityOnce;

-- Final eligible input check: run exactly once at end.
-- This is the handoff contract to RFM scoring: unchanged row grain plus
-- reconciled sales. Passing it protects the integrity of all later findings.
SELECT COUNT_BIG(*) AS Eligible_Order_Lines,
       COUNT_BIG(DISTINCT Row_ID) AS Unique_Eligible_Row_IDs,
       SUM(Sales) AS Eligible_Sales
INTO #EligibleCheck FROM dbo.New_Orders;
SELECT * FROM #EligibleCheck;
IF EXISTS (SELECT 1 FROM #EligibleCheck WHERE Eligible_Order_Lines <> 48247
    OR Unique_Eligible_Row_IDs <> 48247
    OR ABS(Eligible_Sales - CONVERT(decimal(28,12),11824457.7705)) > 0.000001)
    THROW 52023, 'Eligible order count or sales differs from the validated baseline.', 1;
DROP TABLE #EligibleCheck;

PRINT 'PASS: Data preparation matches 51,290 clean rows, 48,247 eligible rows, 795 analytical customers.';
PRINT 'No source tables, RFM snapshots, or existing views were overwritten unless @RefreshExistingViews = 1.';
