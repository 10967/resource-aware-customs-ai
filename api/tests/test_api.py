import pytest

from fastapi.testclient import TestClient

from api.app.main import app
from api.app.services import inference


class FakePipeline:
    """Fake fitted pipeline for backend tests."""

    classes_ = [0, 1]

    def predict_proba(self, dataframe):
        assert len(dataframe) == 1
        return [[0.20, 0.80]]


class FailingPipeline:
    """Fake pipeline simulating an inference failure."""

    classes_ = [0, 1]

    def predict_proba(self, dataframe):
        raise RuntimeError("Simulated model failure")


@pytest.fixture
def model_package(monkeypatch, tmp_path):

    model_file = tmp_path / "model.joblib"
    model_file.touch()

    package = {
        "pipeline": FakePipeline(),
        "threshold": 0.70,
        "input_columns": [
            "declared_value",
            "weight",
            "country"
        ],
        "positive_label": 1
    }

    monkeypatch.setattr(
        inference,
        "MODEL_PATH",
        str(model_file)
    )

    monkeypatch.setattr(
        inference.joblib,
        "load",
        lambda path: package
    )

    inference._model_package = None
    inference._loaded_model_path = None

    yield package

    inference._model_package = None
    inference._loaded_model_path = None


@pytest.fixture
def client():
    return TestClient(
        app,
        raise_server_exceptions=False
    )


@pytest.fixture
def valid_payload():

    return {
        "sample_id": "DECL-001",
        "input_data": {
            "declared_value": 15000,
            "weight": 250,
            "country": "MA"
        }
    }


# --------------------------------------------------
# HEALTH
# --------------------------------------------------

def test_health_endpoint(client, model_package):

    response = client.get("/health")

    assert response.status_code == 200

    data = response.json()

    assert data["status"] == "healthy"
    assert data["model_status"] == "loaded"


def test_health_degraded_without_model(client, monkeypatch, tmp_path):

    missing_path = tmp_path / "missing_model.joblib"

    monkeypatch.setattr(
        inference,
        "MODEL_PATH",
        str(missing_path)
    )

    inference._model_package = None
    inference._loaded_model_path = None

    response = client.get("/health")

    assert response.status_code == 503

    data = response.json()

    assert data["status"] == "degraded"
    assert data["model_status"] == "unavailable"


def test_model_is_loaded_during_startup(monkeypatch):
    from api.app import main as app_module

    calls = []

    def fake_load_model_package():
        calls.append(True)
        return {}

    monkeypatch.setattr(
        app_module,
        "load_model_package",
        fake_load_model_package
    )

    with TestClient(app):
        pass

    assert calls == [True]


# --------------------------------------------------
# PREDICTION
# --------------------------------------------------

def test_predict_endpoint(client, model_package, valid_payload):

    response = client.post(
        "/predict",
        json=valid_payload
    )

    assert response.status_code == 200

    data = response.json()

    assert data["sample_id"] == "DECL-001"
    assert data["risk_class"] == 1
    assert data["risk_probability"] == pytest.approx(0.80)
    assert data["inference_time_ms"] >= 0


def test_prediction_uses_threshold(
    client,
    model_package,
    valid_payload
):

    model_package["threshold"] = 0.90

    inference._model_package = None

    response = client.post(
        "/predict",
        json=valid_payload
    )

    assert response.status_code == 200

    assert response.json()["risk_class"] == 0
    assert response.json()["risk_probability"] == pytest.approx(0.80)


def test_predict_missing_feature(
    client,
    model_package,
    valid_payload
):

    del valid_payload["input_data"]["country"]

    response = client.post(
        "/predict",
        json=valid_payload
    )

    assert response.status_code == 422
    assert "country" in response.json()["detail"]


def test_predict_invalid_request(client):

    response = client.post(
        "/predict",
        json={
            "sample_id": "DECL-001"
        }
    )

    assert response.status_code == 422


def test_predict_without_model(client, monkeypatch, tmp_path, valid_payload):

    missing_path = tmp_path / "missing_model.joblib"

    monkeypatch.setattr(
        inference,
        "MODEL_PATH",
        str(missing_path)
    )

    inference._model_package = None
    inference._loaded_model_path = None

    response = client.post(
        "/predict",
        json=valid_payload
    )

    assert response.status_code == 503


def test_predict_inference_exception(
    client,
    model_package,
    valid_payload
):

    model_package["pipeline"] = FailingPipeline()

    inference._model_package = None

    response = client.post(
        "/predict",
        json=valid_payload
    )

    assert response.status_code == 500


# --------------------------------------------------
# PROMETHEUS
# --------------------------------------------------

def test_metrics_endpoint(client):

    response = client.get("/metrics")

    assert response.status_code == 200

    assert "http_requests_total" in response.text
    assert "http_request_duration_seconds" in response.text
    assert "inference_duration_seconds" in response.text


def test_metrics_uses_multiprocess_registry_when_configured(
    client,
    monkeypatch,
):
    from api.app.routes import metrics as metrics_route

    registry = object()
    collector_calls = []
    generated_registries = []

    monkeypatch.setenv("PROMETHEUS_MULTIPROC_DIR", "metrics-data")
    monkeypatch.setattr(
        metrics_route,
        "CollectorRegistry",
        lambda: registry
    )
    monkeypatch.setattr(
        metrics_route.multiprocess,
        "MultiProcessCollector",
        lambda value: collector_calls.append(value)
    )
    monkeypatch.setattr(
        metrics_route,
        "generate_latest",
        lambda value: generated_registries.append(value) or b"metrics"
    )

    response = client.get("/metrics")

    assert response.status_code == 200
    assert response.content == b"metrics"
    assert collector_calls == [registry]
    assert generated_registries == [registry]


def test_prediction_is_recorded_in_metrics(
    client,
    model_package,
    valid_payload
):

    client.post(
        "/predict",
        json=valid_payload
    )

    response = client.get("/metrics")

    assert response.status_code == 200

    assert 'endpoint="/predict"' in response.text
    assert 'status_code="200"' in response.text


def test_validation_error_is_recorded_in_metrics(
    client,
    model_package
):

    client.post(
        "/predict",
        json={
            "sample_id": "DECL-001"
        }
    )

    response = client.get("/metrics")

    assert response.status_code == 200

    assert 'endpoint="/predict"' in response.text
    assert 'status_code="422"' in response.text


def test_inference_exception_is_recorded_in_metrics(
    client,
    model_package,
    valid_payload
):

    model_package["pipeline"] = FailingPipeline()

    inference._model_package = None

    response = client.post(
        "/predict",
        json=valid_payload
    )

    assert response.status_code == 500

    metrics = client.get("/metrics").text

    assert 'endpoint="/predict"' in metrics
    assert 'status_code="500"' in metrics


def test_failed_inference_duration_is_recorded(
    client,
    model_package,
    valid_payload
):

    model_package["pipeline"] = FailingPipeline()

    inference._model_package = None

    response = client.post(
        "/predict",
        json=valid_payload
    )

    assert response.status_code == 500

    metrics = client.get("/metrics").text

    assert "inference_duration_seconds_count" in metrics