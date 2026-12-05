"""
HCP Targeting & Promotion Incrementality - Streamlit in Snowflake app.
Reads only the ANALYTICS-layer tables built by sql/03 and python/04.
All data is SIMULATED (see README).
"""
import streamlit as st
from snowflake.snowpark.context import get_active_session

st.set_page_config(page_title="HCP Targeting & Incrementality", layout="wide")
session = get_active_session()
DB = "HCP_ANALYTICS.ANALYTICS"


@st.cache_data(ttl=600)
def q(sql: str):
    return session.sql(sql).to_pandas()


st.title("HCP Targeting & Promotion Incrementality")
st.caption("Type-2 diabetes brand | SIMULATED data for portfolio purposes")

lift = q(f"SELECT METRIC, VALUE FROM {DB}.LIFT_SUMMARY").set_index("METRIC")["VALUE"]

tab1, tab2, tab3 = st.tabs(["1. Segments", "2. Did promotion work?", "3. Who to target next"])

# ------------------------------------------------------------------ segments
with tab1:
    seg = q(f"SELECT * FROM {DB}.SEGMENT_SUMMARY ORDER BY SEGMENT")
    st.subheader("Audience sizing by segment (2024 baseline)")
    st.dataframe(seg, hide_index=True, use_container_width=True)
    c1, c2 = st.columns(2)
    c1.markdown("**Share of market TRx by segment**")
    c1.bar_chart(seg, x="SEGMENT", y="PCT_MARKET_TRX")
    c2.markdown("**% of HCPs currently engaged**")
    c2.bar_chart(seg, x="SEGMENT", y="PCT_ENGAGED")
    st.info("Segment A (high volume, low brand share) holds the most headroom "
            "but is engaged less than Segment B, which is already loyal.")

    st.subheader("Channel overlap (HCPs reached by both channels)")
    ov = q(f"SELECT * FROM {DB}.CHANNEL_OVERLAP")
    st.dataframe(ov.pivot(index="CHANNEL_A", columns="CHANNEL_B", values="N_HCPS_BOTH").fillna(0).astype(int),
                 use_container_width=True)

# ------------------------------------------------------------------ incrementality
with tab2:
    k1, k2, k3, k4 = st.columns(4)
    k1.metric("Naive lift", f"{lift['naive_lift']:+.1%}")
    k2.metric("PSM lift (ATT)", f"{lift['psm_lift_att']:+.1%}",
              f"95% CI {lift['ci_95_low']:+.1%} to {lift['ci_95_high']:+.1%}", delta_color="off")
    k3.metric("Incremental brand TRx", f"{lift['incremental_brand_trx']:,.0f}")
    k4.metric("Propensity ROC-AUC", f"{lift['propensity_auc']:.2f}")
    st.write("The naive comparison overstates the effect because larger prescribers are both "
             "more likely to be promoted and would have grown anyway. Propensity score "
             "matching compares each engaged HCP with a similar non-engaged HCP.")

    c1, c2 = st.columns(2)
    c1.markdown("**Covariate balance (|SMD| < 0.1 = balanced)**")
    c1.dataframe(q(f"SELECT * FROM {DB}.PSM_BALANCE"), hide_index=True, use_container_width=True)
    c2.markdown("**Lift by number of touches (diminishing returns)**")
    c2.bar_chart(q(f"SELECT * FROM {DB}.FREQUENCY_CURVE"), x="TOUCH_BAND", y="AVG_LIFT")

    truth = q(f"SELECT VALUE FROM {DB}.SIM_GRADE")["VALUE"][0]
    st.success(f"Validation: planted true lift was {truth:+.2%}; PSM recovered "
               f"{lift['psm_lift_att']:+.2%}, the naive method {lift['naive_lift']:+.2%}.")

# ------------------------------------------------------------------ lookalike
with tab3:
    st.subheader("Lookalike target list: non-engaged HCPs most similar to best responders")
    dec = st.slider("Minimum lookalike decile", 1, 10, 9)
    tg = q(f"""SELECT t.*, s.SEGMENT FROM {DB}.LOOKALIKE_TARGETS t
               JOIN {DB}.HCP_SEGMENTS s ON s.HCP_ID = t.HCP_ID""")
    tg = tg[tg["LOOKALIKE_DECILE"] >= dec].sort_values("LOOKALIKE_SCORE", ascending=False)
    a, b = st.columns(2)
    a.metric("HCPs in target list", f"{len(tg):,}")
    b.metric("Their 2024 market TRx", f"{tg['MARKET_TRX_2024'].sum():,.0f}")
    st.bar_chart(tg["SEGMENT"].value_counts())
    st.dataframe(tg, hide_index=True, use_container_width=True)
