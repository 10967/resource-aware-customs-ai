"""Robust valuation references and deployable unsupervised scorer."""
import numpy as np
import pandas as pd
from sklearn.base import BaseEstimator, TransformerMixin
from sklearn.ensemble import IsolationForest
from sklearn.pipeline import Pipeline

from .data import load_data

PRICE, MASS, HS = "Item Price", "Net Mass", "HS6 Code"
INPUTS = [PRICE, MASS, HS]
FEATURES = ["log_price", "log_mass", "log_unit", "delta", "robust_z"]
VERSION = "valuation-1.0"


def declarations():
    rows = load_data()
    rows[HS] = rows[HS].astype("string").str.zfill(6)
    return rows


def clean(rows):
    x = rows[INPUTS].copy()
    for col in (PRICE, MASS):
        x[col] = pd.to_numeric(x[col], errors="coerce").astype(float)
    code = x[HS].astype("string").str.strip().str.replace(r"\.0$", "", regex=True)
    x[HS] = code.where(code.str.fullmatch(r"[0-9]{1,6}")).str.zfill(6)
    return x


def eligible(x):
    return (np.isfinite(x[[PRICE, MASS]]) & (x[[PRICE, MASS]] > 0)).all(axis=1)


def logs(x):
    a, b = np.log(x[PRICE]), np.log(x[MASS])
    return pd.DataFrame(dict(log_price=a, log_mass=b, log_unit=a-b))


class References(TransformerMixin, BaseEstimator):
    def fit(self, x, y=None):
        values = logs(x).log_unit
        center = values.median()
        self.global_ = (center, max(float((values-center).abs().median()), 1e-6))
        self.tables_ = {}
        for n in (6, 4, 2):
            keys = x[HS].str[:n]
            groups = values.groupby(keys)
            table = groups.agg(["size", "median"])
            table["mad"] = (values-groups.transform("median")).abs().groupby(keys).median()
            self.tables_[n] = table[(table["size"] >= 20) & (table.mad > 1e-6)]
        return self

    def transform(self, x):
        f = logs(x)
        center, mad = [pd.Series(v, index=x.index) for v in self.global_]
        f["level"] = "global"
        for n in (2, 4, 6):
            table = self.tables_[n]
            key = x[HS].str[:n]
            known = key.isin(table.index)
            center = key.map(table["median"]).where(known, center)
            mad = key.map(table["mad"]).where(known, mad)
            f.loc[known, "level"] = f"HS{n}"
        f["delta"] = f.log_unit - center
        f["robust_z"] = f.delta / (1.4826 * mad)
        f[HS] = x[HS]
        return f


class Forests(BaseEstimator):
    def __init__(self, contamination=0.05, local=False):
        self.contamination = contamination
        self.local = local

    def fit(self, x, y=None):
        self.models_ = {}
        groups = {"global": x}
        if self.local:
            groups.update({k: g for k, g in x.groupby(HS) if len(g) >= 500})
        for key, group in groups.items():
            self.models_[key] = IsolationForest(
                n_estimators=100, contamination=self.contamination, random_state=42, n_jobs=1
            ).fit(group[FEATURES])
        return self

    def score_frame(self, f):
        route = f[HS].where(f[HS].isin(self.models_), "global")
        out = pd.DataFrame(index=f.index)
        for key, group in f.groupby(route):
            model = self.models_[key]
            scores = -model.score_samples(group[FEATURES])
            out.loc[group.index, "anomaly_score"] = scores
            out.loc[group.index, "threshold"] = -model.offset_
        out["is_anomaly"] = out.anomaly_score > out.threshold
        out["reference"] = f.level
        out["route"] = route
        out["valuation_direction"] = np.select(
            [f.robust_z < -2, f.robust_z > 2], ["low", "high"], default="undetermined")
        out.loc[f.level == "global", "valuation_direction"] = "undetermined"
        return out


def train(rows, contamination=0.05, local=False):
    x = clean(rows)
    valid = x[eligible(x)]
    if valid.empty:
        raise ValueError("No positive finite price and mass pairs")
    pipe = Pipeline([("references", References()), ("forest", Forests(contamination, local))])
    pipe.fit(valid)
    pipe.model_version = VERSION
    return pipe


def predict(model, rows):
    """Return a frame in input order. Unscorable rows have nullable decisions."""
    x = clean(rows).reset_index(drop=True)
    valid = x[eligible(x)]
    if len(valid):
        out = model[-1].score_frame(model[0].transform(valid)).reindex(x.index)
    else:
        out = pd.DataFrame(index=x.index, columns=[
            "anomaly_score", "threshold", "is_anomaly", "reference", "route", "valuation_direction"])
    out["is_anomaly"] = out.is_anomaly.astype("boolean")
    out["model_version"] = model.model_version
    out["status"] = np.where(eligible(x), "scored", "invalid_price_or_mass")
    out.index = rows.index
    return out


def predict_one(model, payload):
    row = {k: payload.get(k) for k in INPUTS}
    result = predict(model, pd.DataFrame([row])).iloc[0].to_dict()
    return {k: None if pd.isna(v) else v for k, v in result.items()}
