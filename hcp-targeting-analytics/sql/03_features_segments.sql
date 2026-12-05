-- =====================================================================
-- 03_features_segments.sql
-- STAGING : one clean view per source
-- ANALYTICS.HCP_FEATURES : one row per HCP with everything a model needs
-- ANALYTICS.HCP_SEGMENTS : value x opportunity segmentation + audience sizing
-- ANALYTICS.CHANNEL_OVERLAP : which channels reach the same doctors
-- NOTE: SIM_TRUTH is never referenced here (no leakage of the planted answer).
-- =====================================================================
USE ROLE HCP_ANALYST_ROLE;
USE WAREHOUSE HCP_WH;

-- ---------- STAGING: pivot Rx to one row per HCP (pre vs post) ----------
CREATE OR REPLACE VIEW HCP_ANALYTICS.STAGING.STG_RX_PRE_POST AS
SELECT hcp_id,
       MAX(IFF(rx_year = 2024, market_trx, NULL)) AS market_trx_2024,
       MAX(IFF(rx_year = 2024, brand_trx,  NULL)) AS brand_trx_2024,
       MAX(IFF(rx_year = 2025, market_trx, NULL)) AS market_trx_2025,
       MAX(IFF(rx_year = 2025, brand_trx,  NULL)) AS brand_trx_2025
FROM HCP_ANALYTICS.RAW.RX_ANNUAL
GROUP BY hcp_id;

-- ---------- STAGING: engagement summarised per HCP ----------
CREATE OR REPLACE VIEW HCP_ANALYTICS.STAGING.STG_ENGAGEMENT_HCP AS
SELECT hcp_id,
       COUNT(*)                                   AS n_touches,
       COUNT(DISTINCT channel)                    AS n_channels,
       COUNT_IF(channel = 'Rep Visit')            AS n_rep_visit,
       COUNT_IF(channel = 'Email')                AS n_email,
       COUNT_IF(channel = 'Webinar')              AS n_webinar,
       COUNT_IF(channel = 'Speaker Event')        AS n_speaker,
       MIN(event_date)                            AS first_touch_date
FROM HCP_ANALYTICS.RAW.ENGAGEMENT_EVENTS
GROUP BY hcp_id;

-- ---------- ANALYTICS: feature table ----------
CREATE OR REPLACE TABLE HCP_ANALYTICS.ANALYTICS.HCP_FEATURES AS
SELECT h.hcp_id, h.specialty, h.region, h.years_in_practice, h.digital_affinity,
       h.diabetes_patients,
       r.market_trx_2024, r.brand_trx_2024, r.market_trx_2025, r.brand_trx_2025,
       DIV0(r.brand_trx_2024, r.market_trx_2024)                AS brand_share_2024,
       DIV0(r.brand_trx_2025, r.market_trx_2025)                AS brand_share_2025,
       -- OUTCOME: relative growth in brand share, 2025 vs 2024
       DIV0(DIV0(r.brand_trx_2025, r.market_trx_2025),
            DIV0(r.brand_trx_2024, r.market_trx_2024)) - 1      AS share_growth,
       -- TREATMENT flag + frequency (left join: non-engaged get 0)
       IFF(e.hcp_id IS NOT NULL, 1, 0)                          AS is_engaged,
       COALESCE(e.n_touches, 0)  AS n_touches,  COALESCE(e.n_channels, 0)  AS n_channels,
       COALESCE(e.n_rep_visit, 0) AS n_rep_visit, COALESCE(e.n_email, 0)   AS n_email,
       COALESCE(e.n_webinar, 0)  AS n_webinar,  COALESCE(e.n_speaker, 0)   AS n_speaker
FROM HCP_ANALYTICS.RAW.HCP_MASTER h
JOIN HCP_ANALYTICS.STAGING.STG_RX_PRE_POST r USING (hcp_id)
LEFT JOIN HCP_ANALYTICS.STAGING.STG_ENGAGEMENT_HCP e USING (hcp_id)
WHERE r.brand_trx_2024 > 0;          -- need a baseline to measure growth

-- ---------- ANALYTICS: segmentation ----------
-- Two simple, explainable axes (uses only PRE-period 2024 data):
--   VALUE       = market volume decile (how many diabetes Rx they write)
--   OPPORTUNITY = brand share (low share = room to grow)
CREATE OR REPLACE TABLE HCP_ANALYTICS.ANALYTICS.HCP_SEGMENTS AS
WITH d AS (
    SELECT hcp_id,
           NTILE(10) OVER (ORDER BY market_trx_2024) AS volume_decile,          -- 10 = biggest
           NTILE(3)  OVER (ORDER BY brand_share_2024) AS share_tercile          -- 1 = lowest share
    FROM HCP_ANALYTICS.ANALYTICS.HCP_FEATURES
)
SELECT hcp_id, volume_decile, share_tercile,
       CASE WHEN volume_decile >= 8 AND share_tercile = 1 THEN 'A - Grow: high volume, low share'
            WHEN volume_decile >= 8                       THEN 'B - Defend: high volume, loyal'
            WHEN volume_decile >= 4 AND share_tercile = 1 THEN 'C - Develop: mid volume, low share'
            WHEN volume_decile >= 4                       THEN 'D - Maintain: mid volume'
            ELSE                                               'E - Low priority: low volume' END AS segment
FROM d;

-- Audience sizing per segment (copy into the README / dashboard)
CREATE OR REPLACE VIEW HCP_ANALYTICS.ANALYTICS.SEGMENT_SUMMARY AS
SELECT s.segment,
       COUNT(*)                                        AS n_hcps,
       ROUND(100 * RATIO_TO_REPORT(COUNT(*)) OVER (), 1) AS pct_hcps,
       SUM(f.market_trx_2024)                          AS market_trx_2024,
       ROUND(100 * RATIO_TO_REPORT(SUM(f.market_trx_2024)) OVER (), 1) AS pct_market_trx,
       ROUND(SUM(f.brand_trx_2024) / SUM(f.market_trx_2024), 3)        AS brand_share_2024,
       ROUND(AVG(f.is_engaged), 3)                     AS pct_engaged
FROM HCP_ANALYTICS.ANALYTICS.HCP_SEGMENTS s
JOIN HCP_ANALYTICS.ANALYTICS.HCP_FEATURES f USING (hcp_id)
GROUP BY s.segment;

-- ---------- ANALYTICS: channel overlap (how many HCPs got both channels) ----------
CREATE OR REPLACE VIEW HCP_ANALYTICS.ANALYTICS.CHANNEL_OVERLAP AS
WITH hc AS (SELECT DISTINCT hcp_id, channel FROM HCP_ANALYTICS.RAW.ENGAGEMENT_EVENTS)
SELECT a.channel AS channel_a, b.channel AS channel_b, COUNT(*) AS n_hcps_both
FROM hc a JOIN hc b ON a.hcp_id = b.hcp_id AND a.channel <= b.channel
GROUP BY 1, 2;
