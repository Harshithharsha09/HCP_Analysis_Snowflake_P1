-- =====================================================================
-- 01_generate_data.sql
-- Builds a SIMULATED (clearly labelled) pharma commercial dataset:
--   RAW.HCP_MASTER         one row per doctor (HCP = healthcare professional)
--   RAW.RX_ANNUAL          prescriptions per doctor per year (2024 = pre, 2025 = post)
--   RAW.ENGAGEMENT_EVENTS  promotional touches in Q1 2025 (rep visit, email, ...)
--
-- WHY SIMULATED: real IQVIA / Veeva data is not public. Simulating lets us
-- plant a KNOWN true promotion effect and then test whether our methods
-- (naive comparison vs propensity score matching) recover it.
--
-- REPRODUCIBLE: every "random" number is UNIFORM/NORMAL seeded with
-- HASH(hcp_id, '<label>'), so re-running gives identical data.
-- =====================================================================
USE ROLE HCP_ANALYST_ROLE;
USE WAREHOUSE HCP_WH;
USE SCHEMA HCP_ANALYTICS.RAW;

-- ---------------------------------------------------------------------
-- 1) HCP master: 20,000 doctors treating type-2 diabetes
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE HCP_MASTER COMMENT = 'SIMULATED HCP universe' AS
WITH base AS (
    SELECT SEQ4() + 1 AS hcp_id
    FROM TABLE(GENERATOR(ROWCOUNT => 20000))
),
attrs AS (
    SELECT
        hcp_id,
        UNIFORM(0::FLOAT, 1::FLOAT, HASH(hcp_id, 'spec'))   AS u_spec,
        UNIFORM(0::FLOAT, 1::FLOAT, HASH(hcp_id, 'region')) AS u_region,
        NORMAL(0, 1, HASH(hcp_id, 'patients'))              AS z_patients
    FROM base
)
SELECT
    'HCP' || LPAD(hcp_id, 6, '0') AS hcp_id,
    CASE WHEN u_spec < 0.08 THEN 'Endocrinology'          -- specialists: few but high volume
         WHEN u_spec < 0.45 THEN 'Internal Medicine'
         WHEN u_spec < 0.85 THEN 'Family Medicine'
         ELSE 'Nurse Practitioner' END AS specialty,
    CASE WHEN u_region < 0.25 THEN 'North' WHEN u_region < 0.50 THEN 'South'
         WHEN u_region < 0.75 THEN 'East'  ELSE 'West' END AS region,
    UNIFORM(2, 40, HASH(hcp_id, 'yrs'))                AS years_in_practice,
    UNIFORM(0::FLOAT, 1::FLOAT, HASH(hcp_id, 'dig'))   AS digital_affinity,  -- 0..1, likes digital channels
    -- diabetes patient panel: depends on specialty, right-skewed (log-normal)
    ROUND(CASE WHEN u_spec < 0.08 THEN 400 WHEN u_spec < 0.45 THEN 150
               WHEN u_spec < 0.85 THEN 120 ELSE 60 END * EXP(0.6 * z_patients)) AS diabetes_patients
FROM attrs;

-- ---------------------------------------------------------------------
-- 2) Hidden "truth" table: who got promoted, how often, and the TRUE effect.
--    Kept in a separate schema-level table so analysis code never uses
--    TRUE_EFFECT (it is only used at the end to grade our estimates).
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE SIM_TRUTH COMMENT = 'SIMULATION ONLY: planted truth, never used as a model input' AS
WITH pre AS (
    SELECT
        h.*,
        ROUND(diabetes_patients * 4 * EXP(0.15 * NORMAL(0, 1, HASH(hcp_id, 'mkt24')))) AS market_trx_2024,
        LEAST(0.60, GREATEST(0.01,
              0.12 + IFF(specialty = 'Endocrinology', 0.10, 0)
                   + 0.06 * NORMAL(0, 1, HASH(hcp_id, 'share24'))))                  AS brand_share_2024
    FROM HCP_MASTER h
),
prop AS (
    SELECT *,
        (LN(market_trx_2024) - 6.2) AS size_z,      -- centred log volume (the CONFOUNDER)
        -- probability of being targeted: companies target big, specialist, brand-friendly docs
        1 / (1 + EXP(-(-1.0 + 1.1 * (LN(market_trx_2024) - 6.2)
                       + 0.8 * IFF(specialty = 'Endocrinology', 1, 0)
                       + 4.0 * (brand_share_2024 - 0.13)))) AS p_engaged
    FROM pre
),
treat AS (
    SELECT *,
        UNIFORM(0::FLOAT, 1::FLOAT, HASH(hcp_id, 'treat')) < p_engaged AS is_engaged
    FROM prop
)
SELECT *,
    -- number of promotional touches (1..30), more for higher-propensity docs
    IFF(is_engaged,
        LEAST(30, 1 + FLOOR(-LN(UNIFORM(0.0001::FLOAT, 1::FLOAT, HASH(hcp_id, 'n'))) * 4 * (0.5 + p_engaged))),
        0) AS n_touches,
    -- TRUE relative lift in brand share: up to +20%, with diminishing returns
    IFF(is_engaged, 0.20 * (1 - EXP(-n_touches / 4)), 0) AS true_effect
FROM treat;

-- ---------------------------------------------------------------------
-- 3) Prescriptions per year (what a claims source like IQVIA would give)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE RX_ANNUAL COMMENT = 'SIMULATED annual TRx per HCP' AS
WITH post AS (
    SELECT *,
        ROUND(market_trx_2024 * (1.03 + 0.05 * NORMAL(0, 1, HASH(hcp_id, 'mkt25')))) AS market_trx_2025,
        LEAST(0.90, GREATEST(0.005,
              brand_share_2024 * (1 + 0.04                 -- natural brand growth for everyone
                                    + 0.05 * size_z        -- big docs grow anyway (confounding!)
                                    + true_effect          -- the planted promotion effect
                                    + 0.08 * NORMAL(0, 1, HASH(hcp_id, 'share25'))))) AS brand_share_2025
    FROM SIM_TRUTH
)
SELECT hcp_id, 2024 AS rx_year, market_trx_2024 AS market_trx,
       ROUND(market_trx_2024 * brand_share_2024) AS brand_trx
FROM post
UNION ALL
SELECT hcp_id, 2025, market_trx_2025, ROUND(market_trx_2025 * brand_share_2025)
FROM post;

-- ---------------------------------------------------------------------
-- 4) Engagement events (what Veeva CRM / email platforms would give)
--    One row per touch, spread over Q1 2025 (the campaign window).
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE ENGAGEMENT_EVENTS COMMENT = 'SIMULATED promotional touches, Q1 2025' AS
WITH slots AS (SELECT SEQ4() + 1 AS touch_no FROM TABLE(GENERATOR(ROWCOUNT => 30))),
touches AS (
    SELECT t.hcp_id, s.touch_no, h.digital_affinity,
           UNIFORM(0::FLOAT, 1::FLOAT, HASH(t.hcp_id, s.touch_no, 'ch')) AS u_ch
    FROM SIM_TRUTH t
    JOIN HCP_MASTER h USING (hcp_id)
    JOIN slots s ON s.touch_no <= t.n_touches
)
SELECT
    hcp_id || '-' || LPAD(touch_no, 2, '0') AS event_id,
    hcp_id,
    -- digital-friendly doctors get more emails/webinars
    CASE WHEN u_ch < 0.45 - 0.20 * digital_affinity THEN 'Rep Visit'
         WHEN u_ch < 0.75                           THEN 'Email'
         WHEN u_ch < 0.90                           THEN 'Webinar'
         ELSE 'Speaker Event' END AS channel,
    DATEADD(day, UNIFORM(0, 89, HASH(hcp_id, touch_no, 'dt')), '2025-01-01'::DATE) AS event_date
FROM touches;
