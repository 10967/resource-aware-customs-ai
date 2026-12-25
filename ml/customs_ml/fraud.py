"""Stateless feature extraction and fresh estimators for each pipeline."""
import joblib
import numpy as np
import psutil
from threading import Event, Thread
from time import perf_counter, process_time

from sklearn.ensemble import RandomForestClassifier
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import (accuracy_score, average_precision_score, confusion_matrix,
                             precision_recall_fscore_support, roc_auc_score)
from sklearn.pipeline import Pipeline
from xgboost import XGBClassifier


import pandas as pd
from sklearn.compose import ColumnTransformer
from sklearn.impute import SimpleImputer
from sklearn.model_selection import train_test_split
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import OneHotEncoder, StandardScaler

NUMERIC = ["Tax Rate", "Net Mass", "Item Price", "Year", "Month", "Day"]
CATEGORICAL = [
    "Office ID", "Import Type", "Import Use", "Payment Type", "Mode of Transport",
    "HS6 Code", "Country of Departure", "Country of Origin", "Tax Type",
    "Country of Origin Indicator",
]
FEATURES = CATEGORICAL[:7] + [NUMERIC[0]] + CATEGORICAL[7:] + NUMERIC[1:]


def extract_features(rows: pd.DataFrame) -> pd.DataFrame:
    dates = pd.to_datetime(rows["Date"], errors="coerce")
    return rows.assign(Year=dates.dt.year, Month=dates.dt.month, Day=dates.dt.day)[FEATURES]


def split_data(rows):
    return train_test_split(rows, test_size=0.2, random_state=42, stratify=rows["Fraud"])


def make_preprocessor():
    numeric = make_pipeline(SimpleImputer(strategy="median"), StandardScaler())
    categorical = make_pipeline(
        SimpleImputer(strategy="most_frequent"), OneHotEncoder(handle_unknown="ignore")
    )
    return ColumnTransformer([("num", numeric, NUMERIC), ("cat", categorical, CATEGORICAL)])


MODELS = ("logistic", "forest", "balanced", "xgboost")
TARGET = 0.70
TOLERANCE = 0.01


def make_model(name, y):
    if name == "logistic":
        clf = LogisticRegression(max_iter=1000, random_state=42)
    elif name in ("forest", "balanced"):
        clf = RandomForestClassifier(
            n_estimators=150, random_state=42, n_jobs=1,
            class_weight="balanced" if name == "balanced" else None,
        )
    elif name == "xgboost":
        clf = XGBClassifier(
            n_estimators=300, max_depth=5, learning_rate=0.05, subsample=0.8,
            colsample_bytree=0.8, scale_pos_weight=float((y == 0).sum() / (y == 1).sum()),
            objective="binary:logistic", eval_metric="aucpr", random_state=42, n_jobs=1,
        )
    else:
        raise ValueError(name)
    return Pipeline([("preprocessor", make_preprocessor()), ("classifier", clf)])


def scores(y, probabilities, threshold):
    predictions = probabilities >= threshold
    precision, recall, f1, _ = precision_recall_fscore_support(
        y, predictions, average="binary", zero_division=0
    )
    return dict(threshold=threshold, accuracy=float(accuracy_score(y, predictions)),
                precision=float(precision), recall=float(recall), f1=float(f1))


def evaluate(y, probabilities, threshold):
    return dict(**scores(y, probabilities, threshold),
                roc_auc=float(roc_auc_score(y, probabilities)),
                pr_auc=float(average_precision_score(y, probabilities)),
                confusion_matrix=confusion_matrix(y, probabilities >= threshold).tolist())


def tune(y, probabilities):
    grid = [scores(y, probabilities, i / 100) for i in range(10, 71, 5)]
    valid = [r for r in grid if r["recall"] >= TARGET]
    best = max(valid, key=lambda r: r["precision"]) if valid else max(
        grid, key=lambda r: r["recall"])
    return best["threshold"], grid


def select(results):
    candidates = [r for r in results if r["validation"]["recall"] >= TARGET]
    if not candidates:
        return max(results, key=lambda r: (r["validation"]["recall"], r["validation"]["f1"]))
    limit = max(r["validation"]["f1"] for r in candidates) - TOLERANCE
    return min((r for r in candidates if r["validation"]["f1"] >= limit),
               key=lambda r: (r["median_ms"], r["peak_rss_mib"], r["bytes"]))


def predict(package, rows):
    """Score raw declarations without labels or server dependencies."""
    p = package["pipeline"].predict_proba(extract_features(rows))[:, 1]
    return p, (p >= package["threshold"]).astype(int)


def train(name, fit, validation, path):
    x, y = extract_features(fit), fit["Fraud"]
    model = make_model(name, y)
    process = psutil.Process()
    done = Event()
    baseline = peak = process.memory_info().rss

    def sample():
        nonlocal peak
        while not done.wait(0.01):
            peak = max(peak, process.memory_info().rss)

    monitor = Thread(target=sample)
    monitor.start()
    try:
        start, cpu = perf_counter(), process_time()
        model.fit(x, y)
        elapsed, cpu_s = perf_counter() - start, process_time() - cpu
    finally:
        done.set()
        monitor.join()
    peak = max(peak, process.memory_info().rss)
    prob = model.predict_proba(extract_features(validation))[:, 1]
    threshold, grid = tune(validation["Fraud"], prob)
    package = dict(pipeline=model, threshold=threshold, positive_label=1,
                   input_columns=FEATURES, model=name)
    joblib.dump(package, path, compress=0)
    durations = []
    for i in range(110):
        row = validation.iloc[[i]]
        start = perf_counter()
        predict(package, row)
        if i >= 10:
            durations.append((perf_counter() - start) * 1000)
    return dict(model=name, validation=evaluate(validation["Fraud"], prob, threshold),
                grid=grid, fit_s=elapsed, cpu_s=cpu_s, bytes=path.stat().st_size,
                peak_rss_mib=peak / 2**20, rss_growth_mib=(peak-baseline) / 2**20,
                median_ms=float(np.median(durations)), p95_ms=float(np.percentile(durations, 95)))
