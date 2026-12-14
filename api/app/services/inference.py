
import os
import time
from pathlib import Path
from threading import Lock
from typing import Any

import joblib
import numpy as np
import pandas as pd


MODEL_PATH = os.getenv("MODEL_PATH", "models/model.joblib")

_model_package = None
_loaded_model_path = None
_model_lock = Lock()


class ModelNotReadyError(Exception):
    """Raised when the ML model is unavailable or invalid."""


class InvalidInputError(Exception):
    """Raised when the prediction input is invalid."""


def load_model_package():
    """
    Load and cache the trained model package.

    Expected package:
        - pipeline
        - threshold
        - input_columns
        - positive_label
    """
    global _model_package, _loaded_model_path

    model_path = str(Path(MODEL_PATH).resolve())

    with _model_lock:
        if (
            _model_package is not None
            and _loaded_model_path == model_path
        ):
            return _model_package

        path = Path(model_path)

        if not path.is_file():
            raise ModelNotReadyError(
                f"Model file not found: {model_path}"
            )

        try:
            package = joblib.load(path)
        except Exception as exc:
            raise ModelNotReadyError(
                f"Unable to load model: {exc}"
            ) from exc

        if not isinstance(package, dict):
            raise ModelNotReadyError(
                "The model package must be a dictionary."
            )

        required_keys = {
            "pipeline",
            "threshold",
            "input_columns",
            "positive_label",
        }

        missing_keys = required_keys - set(package.keys())

        if missing_keys:
            raise ModelNotReadyError(
                f"Missing model package keys: {sorted(missing_keys)}"
            )

        pipeline = package["pipeline"]
        threshold = package["threshold"]
        input_columns = package["input_columns"]
        positive_label = package["positive_label"]

        if not hasattr(pipeline, "predict_proba"):
            raise ModelNotReadyError(
                "The pipeline does not support predict_proba()."
            )

        try:
            threshold = float(threshold)
        except (TypeError, ValueError) as exc:
            raise ModelNotReadyError(
                "The model threshold must be numeric."
            ) from exc

        if not np.isfinite(threshold) or not 0 <= threshold <= 1:
            raise ModelNotReadyError(
                "The model threshold must be between 0 and 1."
            )

        if (
            not isinstance(input_columns, (list, tuple))
            or not input_columns
            or not all(isinstance(col, str) for col in input_columns)
        ):
            raise ModelNotReadyError(
                "Invalid input_columns in model package."
            )

        if len(input_columns) != len(set(input_columns)):
            raise ModelNotReadyError(
                "Duplicate columns found in input_columns."
            )

        classes = list(pipeline.classes_)

        if positive_label not in classes:
            raise ModelNotReadyError(
                f"Positive label {positive_label} is not in model classes {classes}."
            )

        package["threshold"] = threshold

        _model_package = package
        _loaded_model_path = model_path

        return _model_package


def run_inference(input_data: dict[str, Any]) -> dict[str, Any]:
    """
    Run a prediction using the trained Random Forest pipeline.

    Returns:
        risk_class
        risk_probability
        inference_time_ms
    """
    if not isinstance(input_data, dict):
        raise InvalidInputError(
            "input_data must be a JSON object."
        )

    package = load_model_package()

    pipeline = package["pipeline"]
    threshold = package["threshold"]
    input_columns = package["input_columns"]
    positive_label = package["positive_label"]

    missing_columns = [
        column
        for column in input_columns
        if column not in input_data
    ]

    if missing_columns:
        raise InvalidInputError(
            f"Missing required features: {missing_columns}"
        )

    try:
        ordered_data = {
            column: input_data[column]
            for column in input_columns
        }

        input_df = pd.DataFrame(
            [ordered_data],
            columns=input_columns,
        )

    except Exception as exc:
        raise InvalidInputError(
            f"Unable to construct input data: {exc}"
        ) from exc

    start_time = time.perf_counter()

    probabilities = pipeline.predict_proba(input_df)

    inference_time_ms = (
        time.perf_counter() - start_time
    ) * 1000

    classes = list(pipeline.classes_)
    positive_index = classes.index(positive_label)

    risk_probability = float(
        probabilities[0][positive_index]
    )

    if not np.isfinite(risk_probability):
        raise RuntimeError(
            "The model returned an invalid probability."
        )

    risk_class = int(risk_probability >= threshold)

    return {
        "risk_class": risk_class,
        "risk_probability": risk_probability,
        "inference_time_ms": round(inference_time_ms, 3),
    }
