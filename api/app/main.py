import logging
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request

from api.app.routes.health import router as health_router
from api.app.routes.predict import router as predict_router
from api.app.routes.metrics import router as metrics_router
from api.app.services.inference import (
    load_model_package,
    ModelNotReadyError,
)

from api.app.monitoring.metrics import (
    HTTP_REQUESTS,
    HTTP_REQUEST_ERRORS,
    HTTP_REQUEST_DURATION
)

logger = logging.getLogger(__name__)


@asynccontextmanager
async def lifespan(_: FastAPI):
    try:
        load_model_package()
    except ModelNotReadyError as exc:
        logger.error("Model unavailable during startup: %s", exc)

    yield


app = FastAPI(
    title="Customs Risk Analysis API",
    description=(
        "Machine Learning API for customs risk prediction "
        "with resource-aware performance monitoring."
    ),
    version="2.0.0",
    lifespan=lifespan,
)


app.include_router(health_router)
app.include_router(predict_router)
app.include_router(metrics_router)


@app.middleware("http")
async def monitor_requests(request: Request, call_next):

    start_time = time.perf_counter()
    status_code = 500

    try:
        response = await call_next(request)
        status_code = response.status_code
        return response

    finally:
        if request.url.path != "/metrics":

            duration = time.perf_counter() - start_time

            route = request.scope.get("route")
            endpoint = getattr(
                route,
                "path",
                request.url.path
            )

            method = request.method
            status = str(status_code)

            HTTP_REQUESTS.labels(
                method=method,
                endpoint=endpoint,
                status_code=status
            ).inc()

            HTTP_REQUEST_DURATION.labels(
                method=method,
                endpoint=endpoint
            ).observe(duration)

            if status_code >= 400:
                HTTP_REQUEST_ERRORS.labels(
                    method=method,
                    endpoint=endpoint,
                    status_code=status
                ).inc()


@app.get("/")
def root():

    return {
        "message": "Customs Risk Analysis API is running",
        "version": "2.0.0"
    }