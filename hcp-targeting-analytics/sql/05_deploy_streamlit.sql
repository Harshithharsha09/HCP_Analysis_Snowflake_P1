-- =====================================================================
-- 05_deploy_streamlit.sql
-- Deploys the dashboard as a Streamlit in Snowflake app.
-- Upload streamlit/streamlit_app.py to the stage first, e.g. with the CLI:
--   snow stage copy streamlit/streamlit_app.py @HCP_ANALYTICS.ANALYTICS.APP_STAGE --overwrite
-- =====================================================================
USE ROLE HCP_ANALYST_ROLE;
USE WAREHOUSE HCP_WH;
USE SCHEMA HCP_ANALYTICS.ANALYTICS;

CREATE STAGE IF NOT EXISTS APP_STAGE COMMENT = 'Source code for the Streamlit app';

CREATE OR REPLACE STREAMLIT HCP_TARGETING_APP
  ROOT_LOCATION = '@HCP_ANALYTICS.ANALYTICS.APP_STAGE'
  MAIN_FILE = 'streamlit_app.py'
  QUERY_WAREHOUSE = HCP_WH
  TITLE = 'HCP Targeting & Incrementality';
