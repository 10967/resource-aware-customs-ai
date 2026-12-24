#!/usr/bin/env python3
"""Probe availability after operator confirmation; this script does not reset or verify."""

import argparse
import json
import math
import os
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def timestamp() -> dict[str, Any]:
    epoch = time.time()
    return {
        "epoch": epoch,
        "utc": datetime.fromtimestamp(epoch, timezone.utc).isoformat(),
    }


def request(url: str, data: bytes | None, timeout: float) -> tuple[int, bytes]:
    headers = {"Content-Type": "application/json"} if data is not None else {}
    req = urllib.request.Request(url, data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()


def finite_number(value: object) -> bool:
    return (
        isinstance(value, (int, float))
        and not isinstance(value, bool)
        and math.isfinite(value)
    )


def validate_contract(result: object) -> str | None:
    if not isinstance(result, dict):
        return "Response must be a JSON object."

    fields = {
        "risk_class": os.getenv("RESPONSE_RISK_CLASS_FIELD", "risk_class"),
        "risk_probability": os.getenv(
            "RESPONSE_RISK_PROBABILITY_FIELD", "risk_probability"
        ),
        "inference_time_ms": os.getenv(
            "RESPONSE_INFERENCE_TIME_FIELD", "inference_time_ms"
        ),
    }
    if any(not name.strip() for name in fields.values()) or len(set(fields.values())) != 3:
        return "Configured strict response field names must be non-empty and distinct."
    if not all(name in result for name in fields.values()):
        return "Response is missing one or more configured strict-validation fields."

    risk_class = result[fields["risk_class"]]
    if isinstance(risk_class, bool) or risk_class not in (0, 1):
        return "Configured risk_class field is invalid."
    probability = result[fields["risk_probability"]]
    if not finite_number(probability) or not 0 <= probability <= 1:
        return "Configured risk_probability field is invalid."
    inference_time = result[fields["inference_time_ms"]]
    if not finite_number(inference_time) or inference_time < 0:
        return "Configured inference_time_ms field is invalid."
    return None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", required=True)
    parser.add_argument("--payload-file", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument(
        "--confirm-reset",
        action="store_true",
        required=True,
        help="Confirm that an operator performed the reset; the probe does not perform or verify it.",
    )
    parser.add_argument("--payload-index", type=int, default=0)
    parser.add_argument("--health-timeout", type=float, default=900)
    parser.add_argument("--poll-interval", type=float, default=1)
    args = parser.parse_args()
    if not math.isfinite(args.health_timeout) or args.health_timeout <= 0:
        parser.error("--health-timeout must be a positive finite number")
    if not math.isfinite(args.poll_interval) or args.poll_interval <= 0:
        parser.error("--poll-interval must be a positive finite number")
    try:
        expected_status = int(os.getenv("EXPECTED_STATUS_CODE", "200"))
    except ValueError:
        parser.error("EXPECTED_STATUS_CODE must be an integer.")
    if not 100 <= expected_status <= 599:
        parser.error("EXPECTED_STATUS_CODE must be from 100 through 599.")

    output: dict[str, Any] = {
        "experiment_mode": "cold_start",
        "operator_confirmed_reset": args.confirm_reset,
        "reset_performed_by_probe": False,
        "reset_verified_by_probe": False,
        "configuration": {
            "health_timeout_seconds": args.health_timeout,
            "poll_interval_seconds": args.poll_interval,
            "prediction_path": os.getenv("PREDICT_PATH", "/predict"),
            "expected_status_code": expected_status,
            "strict_response_validation": os.getenv(
                "STRICT_RESPONSE_VALIDATION", "0"
            ) == "1",
        },
        "availability": {"status": "failed", "attempts": []},
        "first_prediction": {"status": "not_started"},
    }
    started = timestamp()
    output["probe_start"] = started
    deadline = time.monotonic() + args.health_timeout
    health_url = args.host.rstrip("/") + "/health"
    while time.monotonic() < deadline:
        attempt = {"start": timestamp()}
        try:
            code, _ = request(health_url, None, min(10, args.poll_interval + 5))
            attempt["status_code"] = code
            attempt["status"] = "ready" if 200 <= code < 300 else "not_ready"
        except (OSError, TimeoutError, urllib.error.URLError) as error:
            attempt["status"] = "request_error"
            attempt["error"] = str(error)
        attempt["end"] = timestamp()
        output["availability"]["attempts"].append(attempt)
        if attempt["status"] == "ready":
            output["availability"]["status"] = "successful"
            output["availability"]["ready_at"] = attempt["end"]
            break
        time.sleep(args.poll_interval)

    if output["availability"]["status"] == "successful":
        try:
            with open(args.payload_file, encoding="utf-8") as source:
                configured_payload = json.load(source)
            if isinstance(configured_payload, dict):
                if args.payload_index != 0:
                    raise ValueError("Payload index must be 0 when the file contains an object.")
                payload = configured_payload
            elif (
                isinstance(configured_payload, list)
                and configured_payload
                and all(isinstance(item, dict) for item in configured_payload)
            ):
                if not 0 <= args.payload_index < len(configured_payload):
                    raise ValueError(
                        f"Payload index {args.payload_index} is out of range for "
                        f"{len(configured_payload)} payloads."
                    )
                payload = configured_payload[args.payload_index]
            else:
                raise ValueError(
                    "Payload file must contain one object or a non-empty array of objects."
                )
            prediction = output["first_prediction"]
            prediction["payload_index"] = args.payload_index
            prediction["start"] = timestamp()
            started_at = time.monotonic()
            try:
                code, body = request(
                    args.host.rstrip("/") + output["configuration"]["prediction_path"],
                    json.dumps(payload).encode("utf-8"),
                    60,
                )
                prediction["status_code"] = code
                parsed: object
                try:
                    parsed = json.loads(body)
                except (UnicodeDecodeError, json.JSONDecodeError):
                    parsed = None
                strict = os.getenv("STRICT_RESPONSE_VALIDATION", "0") == "1"
                validation_error = (
                    validate_contract(parsed)
                    if code == expected_status and strict
                    else None
                )
                if code != expected_status:
                    prediction["status"] = "failed"
                    prediction["error"] = f"Unexpected HTTP status {code}."
                elif not isinstance(parsed, dict):
                    prediction["status"] = "failed"
                    prediction["error"] = "Prediction response was not a JSON object."
                elif validation_error:
                    prediction["status"] = "failed"
                    prediction["error"] = validation_error
                else:
                    prediction["status"] = "successful"
            except (OSError, TimeoutError, urllib.error.URLError) as error:
                prediction["status"] = "failed"
                prediction["error"] = str(error)
            prediction["latency_ms"] = (time.monotonic() - started_at) * 1000
            prediction["end"] = timestamp()
        except (OSError, ValueError, json.JSONDecodeError) as error:
            output["first_prediction"] = {
                "status": "failed",
                "payload_index": args.payload_index,
                "error": str(error),
            }

    output["probe_end"] = timestamp()
    output["status"] = (
        "successful"
        if output["availability"]["status"] == "successful"
        and output["first_prediction"]["status"] == "successful"
        else "failed"
    )
    output_path = Path(args.output)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(output, indent=2), encoding="utf-8")
    print(json.dumps({
        "status": output["status"],
        "availability": output["availability"]["status"],
        "first_prediction": output["first_prediction"]["status"],
        "output": str(output_path),
    }))
    return 0 if output["status"] == "successful" else 1


if __name__ == "__main__":
    raise SystemExit(main())
