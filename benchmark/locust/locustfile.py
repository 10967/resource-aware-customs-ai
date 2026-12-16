import json
import logging
import os
from pathlib import Path

from locust import HttpUser, task, constant
from locust.exception import StopUser

logger = logging.getLogger(__name__)

# Configuration par variables d'environnement
API_HOST = os.getenv("API_HOST", "http://127.0.0.1:8000")
PREDICT_PATH = os.getenv("PREDICT_PATH", "/predict")

# Chemin du fichier JSON contenant un vrai exemple de requête
PAYLOAD_FILE = Path(
    os.getenv(
        "PAYLOAD_FILE",
        "data/prediction_payload.json"
    )
)


def load_payload():
    """Charge et vérifie le payload réel fourni par l'équipe ML/backend."""

    if not PAYLOAD_FILE.is_file():
        raise FileNotFoundError(
            f"Payload introuvable : {PAYLOAD_FILE.resolve()}"
        )

    with PAYLOAD_FILE.open("r", encoding="utf-8") as file:
        payload = json.load(file)

    if not isinstance(payload, dict):
        raise ValueError("Le payload doit être un objet JSON.")

    if not isinstance(payload.get("sample_id"), str):
        raise ValueError("sample_id doit être une chaîne de caractères.")

    if not payload["sample_id"].strip():
        raise ValueError("sample_id ne peut pas être vide.")

    if not isinstance(payload.get("input_data"), dict):
        raise ValueError("input_data doit être un objet JSON.")

    if not payload["input_data"]:
        raise ValueError("input_data ne peut pas être vide.")

    return payload


class CustomsRiskUser(HttpUser):
    """
    Simule un utilisateur envoyant des demandes
    individuelles de prédiction à l'API G7.
    """

    host = API_HOST

    # Temporisation provisoire entre deux requêtes d'un même utilisateur.
    # Elle devra être validée avant la campagne officielle.
    wait_time = constant(1)

    def on_start(self):
        try:
            self.payload = load_payload()
        except (FileNotFoundError, ValueError, json.JSONDecodeError) as exc:
            logger.error("Configuration du benchmark invalide : %s", exc)
            raise StopUser() from exc

    @task
    def predict_customs_risk(self):
        with self.client.post(
            PREDICT_PATH,
            json=self.payload,
            name="/predict",
            catch_response=True
        ) as response:

            if response.status_code != 200:
                response.failure(
                    f"HTTP {response.status_code}"
                )
                return

            try:
                result = response.json()
            except ValueError:
                response.failure("Réponse JSON invalide")
                return

            required_fields = {
                "sample_id",
                "risk_class",
                "risk_probability",
                "inference_time_ms"
            }

            if not isinstance(result, dict):
                response.failure("La réponse doit être un objet JSON")
                return

            missing = required_fields - result.keys()

            if missing:
                response.failure(
                    f"Champs manquants : {sorted(missing)}"
                )
                return

            if result["sample_id"] != self.payload["sample_id"]:
                response.failure("sample_id incorrect dans la réponse")
                return

            if result["risk_class"] not in (0, 1):
                response.failure("risk_class invalide")
                return

            probability = result["risk_probability"]
            inference_time = result["inference_time_ms"]

            if not isinstance(probability, (int, float)):
                response.failure("risk_probability invalide")
                return

            if not 0 <= probability <= 1:
                response.failure("risk_probability hors limites")
                return

            if not isinstance(inference_time, (int, float)):
                response.failure("inference_time_ms invalide")
                return

            if inference_time < 0:
                response.failure("inference_time_ms négatif")
                return

            response.success()
