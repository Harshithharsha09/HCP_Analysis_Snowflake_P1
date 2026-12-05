-- =====================================================================
-- 02_profiling.sql
-- Data-quality checks you would run on ANY new source before analysis:
-- row counts, keys, nulls, ranges, distributions, referential integrity.
-- =====================================================================
USE ROLE HCP_ANALYST_ROLE;
USE WAREHOUSE HCP_WH;
USE SCHEMA HCP_ANALYTICS.RAW;

-- 1) Is HCP_ID a true primary key? (rows should equal distinct ids)
SELECT COUNT(*) AS n_rows, COUNT(DISTINCT hcp_id) AS n_hcps FROM HCP_MASTER;

-- 2) Nulls per column (COUNT(col) skips nulls, so COUNT(*) - COUNT(col) = nulls)
SELECT COUNT(*) - COUNT(specialty)         AS null_specialty,
       COUNT(*) - COUNT(region)            AS null_region,
       COUNT(*) - COUNT(diabetes_patients) AS null_patients
FROM HCP_MASTER;

-- 3) Distribution of patients: big gap between median and max = right skew,
--    which is why we later use LN() / deciles instead of raw values.
SELECT MIN(diabetes_patients) mn, MEDIAN(diabetes_patients) med,
       AVG(diabetes_patients) avg, MAX(diabetes_patients) mx
FROM HCP_MASTER;

-- 4) Mix by specialty
SELECT specialty, COUNT(*) n, ROUND(100 * RATIO_TO_REPORT(COUNT(*)) OVER (), 1) pct
FROM HCP_MASTER GROUP BY specialty ORDER BY n DESC;

-- 5) Rx sanity: one row per HCP per year, brand TRx never above market TRx
SELECT rx_year, COUNT(*) n, SUM(brand_trx) brand, SUM(market_trx) market,
       ROUND(SUM(brand_trx) / SUM(market_trx), 4) brand_share,
       SUM(IFF(brand_trx > market_trx, 1, 0)) bad_rows
FROM RX_ANNUAL GROUP BY rx_year ORDER BY rx_year;

-- 6) Referential integrity: every event must point to a known HCP (expect 0)
SELECT COUNT(*) AS orphan_events
FROM ENGAGEMENT_EVENTS e LEFT JOIN HCP_MASTER h USING (hcp_id)
WHERE h.hcp_id IS NULL;

-- 7) Events by channel, and dates inside the Q1-2025 campaign window
SELECT channel, COUNT(*) n, MIN(event_date) first_dt, MAX(event_date) last_dt
FROM ENGAGEMENT_EVENTS GROUP BY channel ORDER BY n DESC;
