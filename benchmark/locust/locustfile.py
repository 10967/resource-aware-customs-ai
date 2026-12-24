import json
import math
import os
import random
import tempfile
import threading
import time
import uuid
from pathlib import Path
from typing import Any

from locust import HttpUser, between, events, task
from locust.runners import MasterRunner, WorkerRunner


API_HOST = os.getenv("API_HOST", "http://127.0.0.1:8000")
PREDICT_PATH = os.getenv("PREDICT_PATH", "/predict")
REPOSITORY_ROOT = Path(__file__).resolve().parents[2]

_payloads: list[dict[str, Any]] | None = None
_expected_status_code: int | None = None
_response_fields: dict[str, str] | None = None
_strict_response_validation = False
_payload_order: list[tuple[int, dict[str, Any]]] | None = None
_payload_cycle_index = 0
_payload_cycle_lock = threading.Lock()
_payload_attempts: dict[int, int] = {}
_payload_successes: dict[int, int] = {}
_payload_failures: list[dict[str, Any]] = []
_pending_payload_requests: dict[str, int] = {}
_validated_payload_requests: set[str] = set()
_payload_runtime_errors: list[str] = []


def resolve_payload_path() -> Path:
    configured_value = os.getenv("PAYLOAD_FILE")
    if not configured_value:
        raise ValueError(
            "PAYLOAD_FILE must point to a backend/ML-approved payload file."
        )
    configured_path = Path(configured_value).expanduser()

    if not configured_path.is_absolute():
        configured_path = REPOSITORY_ROOT / configured_path

    return configured_path.resolve()


def load_payloads() -> list[dict[str, Any]]:
    """Load an operator-provided payload object or payload list."""
    payload_path = resolve_payload_path()
    if not payload_path.is_file():
        raise FileNotFoundError(f"Payload file not found: {payload_path}")

    try:
        with payload_path.open("r", encoding="utf-8") as file:
            payload = json.load(file)
    except json.JSONDecodeError as exc:
        raise ValueError(
            f"Payload file contains invalid JSON: {payload_path}"
        ) from exc

    if isinstance(payload, dict):
        payloads = [payload]
    elif isinstance(payload, list):
        payloads = payload
    else:
        raise ValueError("The payload file must contain a JSON object or a JSON array.")

    if not payloads:
        raise ValueError("The payload file must contain at least one payload.")

    if not all(isinstance(item, dict) for item in payloads):
        raise ValueError("Every payload must be a JSON object.")

    return payloads


def validate_configuration(**kwargs: Any) -> None:
    """Validate local settings; strict response checks remain provisional assumptions."""
    global _payloads, _expected_status_code, _response_fields
    global _strict_response_validation, _payload_order

    try:
        expected_status_code = int(os.getenv("EXPECTED_STATUS_CODE", "200"))
    except ValueError as exc:
        raise ValueError("EXPECTED_STATUS_CODE must be an integer.") from exc

    if not 100 <= expected_status_code <= 599:
        raise ValueError(
            "EXPECTED_STATUS_CODE must be between 100 and 599."
        )

    response_fields = {
        "risk_class": os.getenv("RESPONSE_RISK_CLASS_FIELD", "risk_class"),
        "risk_probability": os.getenv(
            "RESPONSE_RISK_PROBABILITY_FIELD", "risk_probability"
        ),
        "inference_time_ms": os.getenv(
            "RESPONSE_INFERENCE_TIME_FIELD", "inference_time_ms"
        ),
    }

    if any(not field.strip() for field in response_fields.values()):
        raise ValueError("Response field names must not be empty.")

    if len(set(response_fields.values())) != len(response_fields):
        raise ValueError("Response field names must be distinct.")

    strict_value = os.getenv("STRICT_RESPONSE_VALIDATION", "0").strip().lower()
    if strict_value not in {"0", "1", "true", "false", "yes", "no"}:
        raise ValueError(
            "STRICT_RESPONSE_VALIDATION must be 0/1, true/false, or yes/no."
        )
    strict_enabled = strict_value in {"1", "true", "yes"}

    official_value = os.getenv("OFFICIAL_CAMPAIGN", "0").strip().lower()
    if official_value not in {"0", "1", "true", "false", "yes", "no"}:
        raise ValueError(
            "OFFICIAL_CAMPAIGN must be 0/1, true/false, or yes/no."
        )
    if official_value in {"1", "true", "yes"} and not strict_enabled:
        raise RuntimeError(
            "An official campaign requires STRICT_RESPONSE_VALIDATION=1 "
            "and an API contract confirmed by the backend/ML team."
        )
    if official_value in {"1", "true", "yes"}:
        contract_value = os.getenv("API_CONTRACT_CONFIRMED", "0").strip().lower()
        if contract_value not in {"1", "true", "yes"}:
            raise RuntimeError(
                "An official campaign requires API_CONTRACT_CONFIRMED=1 "
                "after backend/ML confirmation."
            )

    payloads = load_payloads()

    payload_order = os.getenv("PAYLOAD_ORDER", "deterministic").strip().lower()
    if payload_order not in {"deterministic", "random"}:
        raise ValueError("PAYLOAD_ORDER must be 'deterministic' or 'random'.")

    payload_seed_text = os.getenv("PAYLOAD_SEED", "0").strip()
    try:
        payload_seed = int(payload_seed_text)
    except ValueError as exc:
        raise ValueError("PAYLOAD_SEED must be an integer.") from exc

    _payload_order = list(enumerate(payloads))
    if payload_order == "random":
        random.Random(payload_seed).shuffle(_payload_order)

    _expected_status_code = expected_status_code
    _response_fields = response_fields
    _payloads = payloads
    _strict_response_validation = strict_enabled


def next_payload() -> tuple[dict[str, Any], int]:
    """Return a payload and its original file index."""
    global _payload_cycle_index

    if _payload_order is None:
        raise RuntimeError("Locust payload configuration was not initialized.")

    with _payload_cycle_lock:
        index = _payload_cycle_index % len(_payload_order)
        payload_index, payload = _payload_order[index]
        _payload_cycle_index += 1

    return payload, payload_index


def reset_payload_coverage(**kwargs: Any) -> None:
    with _payload_cycle_lock:
        _payload_attempts.clear()
        _payload_successes.clear()
        _payload_failures.clear()
        _pending_payload_requests.clear()
        _validated_payload_requests.clear()
        _payload_runtime_errors.clear()
    try:
        clear_previous_payload_coverage()
    except OSError as exc:
        with _payload_cycle_lock:
            _payload_runtime_errors.append(
                f"Could not clear previous payload coverage: {exc}"
            )


def record_unhandled_user_error(exception: Exception, **kwargs: Any) -> None:
    user_instance = kwargs.get("user_instance")
    with _payload_cycle_lock:
        source = (
            type(user_instance).__name__
            if user_instance is not None
            else "Locust user"
        )
        _payload_runtime_errors.append(f"{source}: {exception}")


def record_prediction_request(
    request_type: str,
    name: str,
    context: dict[str, Any] | None = None,
    exception: Exception | None = None,
    **kwargs: Any,
) -> None:
    if request_type != "POST" or name != PREDICT_PATH:
        return

    if not context:
        with _payload_cycle_lock:
            _payload_runtime_errors.append(
                "A /predict request event did not include coverage context."
            )
        return

    payload_index = context.get("payload_index")
    coverage_token = context.get("coverage_token")
    if type(payload_index) is not int or not isinstance(coverage_token, str):
        with _payload_cycle_lock:
            _payload_runtime_errors.append(
                "A /predict request event did not include valid coverage context."
            )
        return

    with _payload_cycle_lock:
        if _pending_payload_requests.pop(coverage_token, None) != payload_index:
            _payload_runtime_errors.append(
                f"Unexpected or duplicate /predict event for payload index {payload_index}."
            )
            return

        _payload_attempts[payload_index] = _payload_attempts.get(payload_index, 0) + 1
        validation_succeeded = coverage_token in _validated_payload_requests
        _validated_payload_requests.discard(coverage_token)
        if exception is None and validation_succeeded:
            _payload_successes[payload_index] = (
                _payload_successes.get(payload_index, 0) + 1
            )
        elif exception is None:
            _payload_runtime_errors.append(
                f"/predict for payload index {payload_index} had no validation outcome."
            )
        else:
            _payload_failures.append({
                "payload_index": payload_index,
                "error": str(exception) or "Locust reported a request failure.",
            })


def clear_previous_payload_coverage() -> None:
    coverage_file = os.getenv("PAYLOAD_COVERAGE_FILE")
    if not coverage_file:
        return

    try:
        Path(coverage_file).unlink()
    except FileNotFoundError:
        pass


def write_payload_coverage(environment: Any, **kwargs: Any) -> None:
    """Write process-local coverage; distributed Locust workers are unsupported."""
    coverage_file = os.getenv("PAYLOAD_COVERAGE_FILE")
    if not coverage_file:
        return

    if isinstance(environment.runner, (MasterRunner, WorkerRunner)):
        raise RuntimeError(
            "Payload coverage is process-local and is not aggregated across "
            "distributed Locust workers."
        )

    run_id = os.getenv("PAYLOAD_COVERAGE_RUN_ID")
    if not run_id:
        raise RuntimeError(
            "PAYLOAD_COVERAGE_RUN_ID is required when writing payload coverage."
        )
    if _payload_order is None or not _payload_order:
        raise RuntimeError(
            "Payload coverage cannot be written without initialized payloads."
        )

    with _payload_cycle_lock:
        selected_indices = [index for index, _ in _payload_order]
        attempts = dict(_payload_attempts)
        successes = dict(_payload_successes)
        failures = list(_payload_failures)
        pending_requests = dict(_pending_payload_requests)
        runtime_errors = list(_payload_runtime_errors)

    if runtime_errors:
        raise RuntimeError(
            "Payload coverage is invalid because Locust reported runtime errors: "
            + "; ".join(runtime_errors)
        )
    if pending_requests:
        raise RuntimeError(
            "Payload coverage is invalid because some /predict requests had no "
            "completed Locust request event."
        )

    selected_set = set(selected_indices)
    if (
        not set(attempts).issubset(selected_set)
        or not set(successes).issubset(selected_set)
        or any(successes.get(index, 0) > attempts.get(index, 0) for index in selected_indices)
        or len(failures) != sum(attempts.values()) - sum(successes.values())
    ):
        raise RuntimeError("Payload coverage counters are inconsistent.")

    coverage_path = Path(coverage_file)
    coverage_path.parent.mkdir(parents=True, exist_ok=True)
    payload_coverage = {
        "run_id": run_id,
        "generated_at_epoch": time.time(),
        "order": os.getenv("PAYLOAD_ORDER", "deterministic"),
        "seed": os.getenv("PAYLOAD_SEED", "0"),
        "selected_payload_indices": selected_indices,
        "selected_payload_count": len(selected_indices),
        "requests_sent": sum(attempts.values()),
        "requests_succeeded": sum(successes.values()),
        "requests_failed": sum(attempts.values()) - sum(successes.values()),
        "payloads": [
            {
                "payload_index": index,
                "requests_sent": attempts.get(index, 0),
                "requests_succeeded": successes.get(index, 0),
                "requests_failed": attempts.get(index, 0) - successes.get(index, 0),
            }
            for index in selected_indices
        ],
        "failures": failures,
        "successful_payload_indices": sorted(
            index for index, count in successes.items() if count > 0
        ),
        "successful_request_count_by_index": {
            str(index): count for index, count in sorted(successes.items())
        },
        "status": (
            "complete"
            if all(successes.get(index, 0) > 0 for index in selected_indices)
            else "incomplete"
        ),
    }

    temporary_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=coverage_path.parent,
            prefix=f".{coverage_path.name}.",
            suffix=".tmp",
            delete=False,
        ) as file:
            temporary_path = Path(file.name)
            json.dump(payload_coverage, file, indent=2)
            file.flush()
            os.fsync(file.fileno())
        os.replace(temporary_path, coverage_path)
    finally:
        if temporary_path is not None:
            try:
                temporary_path.unlink()
            except FileNotFoundError:
                pass


clear_previous_payload_coverage()
events.request.add_listener(record_prediction_request)
events.user_error.add_listener(record_unhandled_user_error)
events.test_start.add_listener(reset_payload_coverage)
events.test_stop.add_listener(write_payload_coverage)


events.init.add_listener(validate_configuration)


def is_finite_number(value: object) -> bool:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return False

    return isinstance(value, int) or math.isfinite(value)


class CustomsRiskUser(HttpUser):
    """
    Simule un utilisateur envoyant des demandes
    individuelles de prédiction à l'API G7.
    """

    host = API_HOST

    try:
        wait_min = float(os.getenv("WAIT_MIN_SECONDS", "0.1"))
        wait_max = float(os.getenv("WAIT_MAX_SECONDS", "0.5"))
    except ValueError as exc:
        raise ValueError("WAIT_MIN_SECONDS and WAIT_MAX_SECONDS must be numbers.") from exc

    if not math.isfinite(wait_min) or not math.isfinite(wait_max):
        raise ValueError("WAIT_MIN_SECONDS and WAIT_MAX_SECONDS must be finite numbers.")

    if wait_min < 0 or wait_max < wait_min:
        raise ValueError("Wait bounds must satisfy 0 <= WAIT_MIN_SECONDS <= WAIT_MAX_SECONDS.")

    wait_time = between(wait_min, wait_max)

    def on_start(self):
        if (
            _payloads is None
            or _expected_status_code is None
            or _response_fields is None
        ):
            raise RuntimeError(
                "Locust benchmark configuration was not validated."
            )

        self.payloads = _payloads
        self.expected_status_code = _expected_status_code
        self.response_fields = _response_fields

    @task(20)
    def predict_customs_risk(self):
        payload, payload_index = next_payload()
        coverage_token = uuid.uuid4().hex
        with _payload_cycle_lock:
            _pending_payload_requests[coverage_token] = payload_index

        with self.client.post(
            PREDICT_PATH,
            json=payload,
            name=PREDICT_PATH,
            context={
                "payload_index": payload_index,
                "coverage_token": coverage_token,
            },
            catch_response=True
        ) as response:

            if response.status_code != self.expected_status_code:
                response.failure(
                    f"HTTP {response.status_code}"
                )
                return

            try:
                result = response.json()
            except ValueError:
                response.failure("Réponse JSON invalide")
                return

            required_fields = set(self.response_fields.values())

            if not isinstance(result, dict):
                response.failure("La réponse doit être un objet JSON")
                return

            if not _strict_response_validation:
                response.success()
                with _payload_cycle_lock:
                    _validated_payload_requests.add(coverage_token)
                return

            missing = required_fields - result.keys()

            if missing:
                response.failure(
                    f"Champs manquants : {sorted(missing)}"
                )
                return

            risk_class = result[self.response_fields["risk_class"]]
            # Provisional hypothesis only: risk_class is a JSON integer labeled 0 or 1.
            if type(risk_class) is not int or risk_class not in (0, 1):
                response.failure("risk_class invalide")
                return

            probability = result[self.response_fields["risk_probability"]]
            inference_time = result[self.response_fields["inference_time_ms"]]

            if isinstance(probability, bool) or not isinstance(
                probability, (int, float)
            ):
                response.failure("risk_probability invalide")
                return

            if not is_finite_number(probability) or not 0 <= probability <= 1:
                response.failure("risk_probability hors limites")
                return

            if isinstance(inference_time, bool) or not isinstance(
                inference_time, (int, float)
            ):
                response.failure("inference_time_ms invalide")
                return

            if not is_finite_number(inference_time):
                response.failure("inference_time_ms invalide")
                return

            if inference_time < 0:
                response.failure("inference_time_ms négatif")
                return

            response.success()
            with _payload_cycle_lock:
                _validated_payload_requests.add(coverage_token)

    @task(1)
    def health(self):
        self.client.get("/health", name="/health")
