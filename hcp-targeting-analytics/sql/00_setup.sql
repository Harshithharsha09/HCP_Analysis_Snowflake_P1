-- =====================================================================
-- 00_setup.sql
-- One-time environment setup for the HCP Targeting & Campaign
-- Incrementality Analytics project.
-- Run as ACCOUNTADMIN (only this script needs it).
-- =====================================================================

-- 1) A dedicated role for the project (least privilege: we do not
--    build everything as ACCOUNTADMIN).
USE ROLE SECURITYADMIN;
CREATE ROLE IF NOT EXISTS HCP_ANALYST_ROLE
  COMMENT = 'Owns all objects for the HCP targeting portfolio project';
GRANT ROLE HCP_ANALYST_ROLE TO ROLE SYSADMIN;                -- keep role hierarchy tidy
GRANT ROLE HCP_ANALYST_ROLE TO USER <YOUR_USER>;      -- replace with your Snowflake user name

-- 2) A small, cost-safe warehouse.
--    XSMALL = 1 credit/hour; AUTO_SUSPEND after 60s idle so it never burns credits.
USE ROLE SYSADMIN;
CREATE WAREHOUSE IF NOT EXISTS HCP_WH
  WAREHOUSE_SIZE = 'XSMALL'
  AUTO_SUSPEND = 60
  AUTO_RESUME = TRUE
  INITIALLY_SUSPENDED = TRUE
  COMMENT = 'Compute for HCP targeting project';

-- 3) Database with a layered (medallion-style) schema design:
--    RAW       = data exactly as loaded from source files
--    STAGING   = cleaned, typed, deduplicated (built by dbt)
--    ANALYTICS = business-ready features, segments, model outputs
CREATE DATABASE IF NOT EXISTS HCP_ANALYTICS
  COMMENT = 'HCP segmentation + campaign incrementality portfolio project';
CREATE SCHEMA IF NOT EXISTS HCP_ANALYTICS.RAW;
CREATE SCHEMA IF NOT EXISTS HCP_ANALYTICS.STAGING;
CREATE SCHEMA IF NOT EXISTS HCP_ANALYTICS.ANALYTICS;

-- 4) Hand ownership to the project role.
GRANT OWNERSHIP ON DATABASE HCP_ANALYTICS TO ROLE HCP_ANALYST_ROLE COPY CURRENT GRANTS;
GRANT OWNERSHIP ON ALL SCHEMAS IN DATABASE HCP_ANALYTICS TO ROLE HCP_ANALYST_ROLE COPY CURRENT GRANTS;
GRANT USAGE, OPERATE ON WAREHOUSE HCP_WH TO ROLE HCP_ANALYST_ROLE;

-- 5) From here on, always work as the project role.
USE ROLE HCP_ANALYST_ROLE;
USE WAREHOUSE HCP_WH;
USE SCHEMA HCP_ANALYTICS.RAW;
