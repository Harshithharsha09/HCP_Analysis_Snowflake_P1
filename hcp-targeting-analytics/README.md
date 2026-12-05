# HCP Targeting & Promotion Incrementality Analytics (Snowflake)

> **Business question:** For a type-2 diabetes brand, *which doctors (HCPs) should we target, and did our promotion actually lift prescribing, or would those doctors have grown anyway?*

Built end to end in **Snowflake**: SQL data modelling, Snowpark Python, propensity score matching, lookalike modelling and a Streamlit in Snowflake dashboard.

**Data note:** all data is **simulated** (see [Why simulated?](#why-simulated-data)). Real HCP-level CRM and claims data (IQVIA, Veeva) is not public.

---

## Key findings

| Question | Answer |
|---|---|
| Where is the opportunity? | **Segment A** (high volume, low brand share) is 8% of HCPs and 14% of market TRx at only 6% brand share, but just **42% engaged**, vs 59% for the already-loyal Segment B. |
| Did promotion work? | Yes. **+11.0% relative lift in brand share** (PSM ATT), 95% CI [+10.6%, +11.3%], p < 0.001. That is about **126k incremental brand TRx**. |
| Is the simple comparison OK? | No. The naive engaged-vs-not comparison says **+14.0%**, overstating the effect by about 30%, because large prescribers are both targeted more and grow anyway (confounding). |
| How many touches? | **Diminishing returns:** 1–2 touches give +6%, 3–5 give +12%, 6–10 give +17%, 11+ give +20%. |
| Who next? | A **lookalike list** of non-engaged HCPs who resemble the best responders. The top 2 deciles are 2,739 HCPs writing about 3.1M market TRx. |
| Can we trust the method? | The planted true lift was **+10.85%**. PSM recovered **+10.96%** (error 0.1 pt). The naive method was off by 3.1 pt. |

**Recommendation:** shift promotion from Segment B (loyal) towards Segments A and C (low share, room to grow), prioritising lookalike deciles 9–10. Aim for about 6–10 touches per HCP, where incremental lift starts to flatten.

---

## Architecture

```
RAW (sources)               STAGING (clean views)        ANALYTICS (business-ready)
HCP_MASTER          ─┐      STG_RX_PRE_POST       ─┐     HCP_FEATURES ──► HCP_SEGMENTS / SEGMENT_SUMMARY
RX_ANNUAL           ─┼────► STG_ENGAGEMENT_HCP    ─┴───► CHANNEL_OVERLAP
ENGAGEMENT_EVENTS   ─┘                                   │
SIM_TRUTH (grading only)                                 ▼  Snowpark Python
                                                         LIFT_SUMMARY, PSM_BALANCE, FREQUENCY_CURVE,
                                                         LOOKALIKE_TARGETS, HCP_SCORES
                                                         │
                                                         ▼  Streamlit in Snowflake: HCP_TARGETING_APP
```

## Repo structure

| Path | What it does |
|---|---|
| `sql/00_setup.sql` | Role (least privilege), X-Small auto-suspend warehouse, database, RAW/STAGING/ANALYTICS schemas |
| `sql/01_generate_data.sql` | Reproducible simulated data (hash-seeded) with a **planted** promotion effect and confounding |
| `sql/02_profiling.sql` | Data-quality checks: keys, nulls, skew, ranges, referential integrity |
| `sql/03_features_segments.sql` | Pre/post features, value × opportunity segmentation, audience sizing, channel overlap |
| `python/04_incrementality_model.py` | Propensity model, PSM, balance check, t-test and bootstrap CI, frequency curve, lookalike |
| `streamlit/streamlit_app.py` | 3-tab dashboard: Segments · Did promotion work? · Who to target next |
| `sql/05_deploy_streamlit.sql` | Deploys the app inside Snowflake |

## Method

1. **Design:** pre/post. 2024 is the baseline, engagement happens in Q1 2025, and the outcome is the relative change in brand share from 2024 to 2025.
2. **Segmentation:** market-volume deciles × brand-share terciles, using only 2024 data, giving 5 actionable segments.
3. **Propensity model:** logistic regression for P(engaged | 2024 volume, brand share, specialty, region, tenure, digital affinity). Test ROC-AUC = **0.75**.
4. **Propensity score matching:** 1:1 nearest neighbour on logit(propensity), with replacement, caliper 0.2 SD. 99.8% of engaged HCPs were matched.
5. **Balance check:** standardised mean difference dropped from 0.88 to 0.001 for volume, and every covariate ended below 0.1.
6. **Inference:** paired t-test on matched pairs, plus a 2,000-sample bootstrap 95% CI.
7. **Frequency:** ATT by touch band.
8. **Lookalike:** classifier of *top-quartile responders* vs *non-engaged HCPs* on pre-period traits. Non-engaged HCPs are scored and put into deciles.

## Why simulated data?

Real HCP-level promotion and claims data (IQVIA, Veeva CRM) is proprietary. Simulating has one big advantage: **the true effect is known**, so the analysis can show that the naive method is biased and that PSM recovers the truth. The analysis code never reads `SIM_TRUTH`; it is used only for the final grading step.

## Assumptions & limitations

- **The data is simulated.** Absolute numbers are illustrative; the *method* is the deliverable.
- PSM only controls for **observed** confounders. In real data, unobserved factors (such as a doctor's interest in a brand) could still bias results. A sensitivity analysis or a randomised holdout would be the next step.
- The outcome is a single pre/post period, with no seasonality or multi-touch attribution (MTA).
- The lookalike model is trained on observed responders, so it inherits any targeting bias in past promotion.
- In a real setting, the dashboard should show aggregates, and HCP-level lists should follow compliance rules.

## How to reproduce

```sql
-- in a Snowflake worksheet (ACCOUNTADMIN for step 00 only)
-- run sql/00_setup.sql, then 01, 02, 03
```
```bash
pip install snowflake-snowpark-python scikit-learn scipy pandas
python python/04_incrementality_model.py          # uses your default Snowflake connection
snow stage copy streamlit/streamlit_app.py @HCP_ANALYTICS.ANALYTICS.APP_STAGE --overwrite
# then run sql/05_deploy_streamlit.sql
```

## Skills demonstrated
Snowflake (RBAC, warehouses, stages, views, Snowpark, Streamlit in Snowflake) · SQL (window functions, NTILE, pivots, data-quality checks) · Python (pandas, scikit-learn, scipy) · Propensity score matching · Incrementality · Hypothesis testing and bootstrap CIs · Segmentation and audience sizing · Lookalike modelling · Frequency analysis · Communicating findings and limitations
