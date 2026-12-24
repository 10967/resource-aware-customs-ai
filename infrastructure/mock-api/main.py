
import random
import time

from fastapi import FastAPI
from prometheus_client import CollectorRegistry, Histogram, make_asgi_app, multiprocess
from pydantic import BaseModel


# Initialize FastAPI application
app = FastAPI(title="Customs Risk API (mock)")


# Measure prediction execution time
# (with PROMETHEUS_MULTIPROC_DIR set, each worker writes its values to that dir)
INFERENCE_TIME = Histogram(
    "inference_duration_seconds",
    "Time spent computing one prediction",
)


# Expose Prometheus metrics on /metrics, aggregated across all Uvicorn workers
registry = CollectorRegistry()
multiprocess.MultiProcessCollector(registry)
app.mount("/metrics", make_asgi_app(registry=registry))


# Input data structure
class Declaration(BaseModel):
    declared_value: float
    weight: float
    quantity: int
    country_origin: str
    product_category: str
    previous_anomalies: int


# Health check endpoint
@app.get("/health")
def health():
    return {"status": "ok"}


# Customs risk prediction endpoint
@app.post("/predict")
def predict(item: Declaration):

    start = time.perf_counter()

    # Simulated CPU work to imitate model inference
    total = 0

    for i in range(200_000):
        total += i * i

    duration = time.perf_counter() - start

    # Record inference duration
    INFERENCE_TIME.observe(duration)

    return {
        "risk_class": random.randint(0, 1),
        "risk_probability": round(random.random(), 3),
        "inference_time_ms": round(duration * 1000, 2),
        # Mock service: these values must never be reported as results
        "mock": True,
    }
