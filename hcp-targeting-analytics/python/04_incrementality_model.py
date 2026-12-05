"""
04_incrementality_model.py
Answers: "Did promotion actually lift brand share, and who should we target next?"

Steps
  1. Read HCP_FEATURES from Snowflake (Snowpark)
  2. Naive comparison: engaged vs not engaged   (biased - big docs get engaged more)
  3. Propensity model: P(engaged | pre-period traits), logistic regression, ROC-AUC
  4. Propensity Score Matching (1:1 nearest neighbour, caliper) -> lift (ATT)
  5. Balance check (standardised mean differences) + Welch t-test + 95% bootstrap CI
  6. Frequency curve: lift by number of touches (diminishing returns?)
  7. Lookalike: score non-engaged HCPs on similarity to engaged high-growth HCPs
  8. Write results back to HCP_ANALYTICS.ANALYTICS
  9. Grade against the planted truth (only possible because data is simulated)

Run:  python3 04_incrementality_model.py
"""
import numpy as np
import pandas as pd
from scipy import stats
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import roc_auc_score
from sklearn.model_selection import train_test_split
from sklearn.neighbors import NearestNeighbors
from sklearn.preprocessing import StandardScaler
from snowflake.snowpark import Session

session = Session.builder.getOrCreate()      # uses the default connection
session.use_role("HCP_ANALYST_ROLE")
session.use_warehouse("HCP_WH")
session.use_schema("HCP_ANALYTICS.ANALYTICS")

df = session.table("HCP_FEATURES").to_pandas()
df.columns = df.columns.str.lower()
rng = np.random.default_rng(42)

# ---------------------------------------------------------------- 1. features
# ONLY pre-period (2024) traits: using 2025 data would leak the outcome.
df["log_market_trx_2024"] = np.log(df["market_trx_2024"])
X = pd.get_dummies(
    df[["log_market_trx_2024", "brand_share_2024", "years_in_practice",
        "digital_affinity", "specialty", "region"]],
    columns=["specialty", "region"], drop_first=True, dtype=float)
T = df["is_engaged"].values
Y = df["share_growth"].values

# ---------------------------------------------------------------- 2. naive
naive = Y[T == 1].mean() - Y[T == 0].mean()
print(f"Naive lift (engaged - not engaged): {naive:+.4f}")

# ---------------------------------------------------------------- 3. propensity model
scaler = StandardScaler().fit(X)
Xs = scaler.transform(X)
X_tr, X_te, T_tr, T_te = train_test_split(Xs, T, test_size=0.3, random_state=42, stratify=T)
ps_model = LogisticRegression(max_iter=1000).fit(X_tr, T_tr)
auc = roc_auc_score(T_te, ps_model.predict_proba(X_te)[:, 1])
print(f"Propensity model test ROC-AUC: {auc:.3f}")
df["propensity"] = ps_model.predict_proba(Xs)[:, 1]   # refit not needed for matching

# ---------------------------------------------------------------- 4. matching
# Match each engaged HCP to the non-engaged HCP with the closest propensity
# (on the logit scale), with replacement, within a caliper of 0.2 SD.
logit = np.log(df["propensity"] / (1 - df["propensity"]))
caliper = 0.2 * logit.std()
treated, control = df[T == 1], df[T == 0]
nn = NearestNeighbors(n_neighbors=1).fit(logit[T == 0].values.reshape(-1, 1))
dist, idx = nn.kneighbors(logit[T == 1].values.reshape(-1, 1))
keep = dist[:, 0] <= caliper
m_t = treated[keep].reset_index(drop=True)
m_c = control.iloc[idx[keep, 0]].reset_index(drop=True)
diff = m_t["share_growth"].values - m_c["share_growth"].values
att = diff.mean()
print(f"Matched {keep.sum()} of {len(treated)} engaged HCPs ({keep.mean():.1%})")
print(f"PSM lift (ATT): {att:+.4f}")

# ---------------------------------------------------------------- 5. balance + tests
def smd(a, b):
    """Standardised mean difference: |SMD| < 0.1 means groups are balanced."""
    return (a.mean() - b.mean()) / np.sqrt((a.var() + b.var()) / 2)

bal_rows = []
for col in ["log_market_trx_2024", "brand_share_2024", "years_in_practice", "digital_affinity"]:
    bal_rows.append({"feature": col,
                     "smd_before": smd(treated[col], control[col]),
                     "smd_after": smd(m_t[col], m_c[col])})
balance = pd.DataFrame(bal_rows)
print(balance.round(3).to_string(index=False))

t_stat, p_val = stats.ttest_rel(m_t["share_growth"], m_c["share_growth"])   # paired: matched pairs
boot = [rng.choice(diff, len(diff)).mean() for _ in range(2000)]
ci_lo, ci_hi = np.percentile(boot, [2.5, 97.5])
print(f"Paired t-test p-value: {p_val:.2e} | 95% bootstrap CI: [{ci_lo:+.4f}, {ci_hi:+.4f}]")

# Incremental brand TRx: lift x baseline brand TRx of the matched engaged HCPs
incr_trx = (diff * m_t["brand_trx_2024"].values).sum()
print(f"Estimated incremental brand TRx in 2025: {incr_trx:,.0f}")

# ---------------------------------------------------------------- 6. frequency curve
m_t["touch_band"] = pd.cut(m_t["n_touches"], [0, 2, 5, 10, 30],
                           labels=["1-2", "3-5", "6-10", "11+"])
m_t["lift"] = diff
freq = (m_t.groupby("touch_band", observed=True)
           .agg(n_hcps=("lift", "size"), avg_lift=("lift", "mean"))
           .reset_index())
print(freq.round(4).to_string(index=False))

# ---------------------------------------------------------------- 7. lookalike
# "Seed" audience = engaged HCPs whose share grew most (top quartile).
# Train a classifier seed vs everyone-not-engaged on pre-period traits, then
# score non-engaged HCPs: high score = looks like our best responders.
seed = (T == 1) & (Y >= np.quantile(Y[T == 1], 0.75))
pool = T == 0
mask = seed | pool
la_model = LogisticRegression(max_iter=1000).fit(Xs[mask], seed[mask].astype(int))
df["lookalike_score"] = la_model.predict_proba(Xs)[:, 1]
targets = df[pool].copy()
targets["lookalike_decile"] = pd.qcut(targets["lookalike_score"].rank(method="first"),
                                      10, labels=range(1, 11)).astype(int)   # 10 = most similar
targets = targets[["hcp_id", "specialty", "region", "market_trx_2024",
                   "brand_share_2024", "lookalike_score", "lookalike_decile"]]
print(f"Lookalike targets (decile 10): {(targets.lookalike_decile == 10).sum()} HCPs")

# ---------------------------------------------------------------- 8. write back
summary = pd.DataFrame([
    ("naive_lift", naive), ("psm_lift_att", att), ("ci_95_low", ci_lo), ("ci_95_high", ci_hi),
    ("p_value", p_val), ("propensity_auc", auc), ("matched_pairs", keep.sum()),
    ("match_rate", keep.mean()), ("incremental_brand_trx", incr_trx)],
    columns=["metric", "value"])

def save(pdf, name):
    pdf = pdf.copy()
    pdf.columns = [c.upper() for c in pdf.columns]
    for c in pdf.select_dtypes("category").columns:
        pdf[c] = pdf[c].astype(str)
    session.write_pandas(pdf, name, auto_create_table=True, overwrite=True)

save(summary, "LIFT_SUMMARY")
save(balance, "PSM_BALANCE")
save(freq, "FREQUENCY_CURVE")
save(targets, "LOOKALIKE_TARGETS")
save(df[["hcp_id", "propensity", "lookalike_score"]], "HCP_SCORES")
print("Results written to HCP_ANALYTICS.ANALYTICS")

# ---------------------------------------------------------------- 9. grade vs truth
# Only possible with simulated data: compare estimates to the planted effect.
truth = session.sql("""
    SELECT AVG(t.true_effect) AS true_att
    FROM HCP_ANALYTICS.RAW.SIM_TRUTH t
    JOIN HCP_ANALYTICS.ANALYTICS.HCP_FEATURES f USING (hcp_id)
    WHERE t.is_engaged""").to_pandas()
true_att = float(truth["TRUE_ATT"][0])
print(f"\nPLANTED TRUE LIFT: {true_att:+.4f} | naive error: {naive - true_att:+.4f}"
      f" | PSM error: {att - true_att:+.4f}")
save(pd.DataFrame([("true_att_planted", true_att)], columns=["metric", "value"]), "SIM_GRADE")
