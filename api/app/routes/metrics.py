import os

from fastapi import APIRouter, Response

from prometheus_client import (
    REGISTRY,
    CollectorRegistry,
    generate_latest,
    CONTENT_TYPE_LATEST,
    multiprocess,
)


router = APIRouter()


@router.get(
    "/metrics",
    include_in_schema=False
)
def get_metrics():
    registry = REGISTRY
    if os.getenv("PROMETHEUS_MULTIPROC_DIR"):
        registry = CollectorRegistry()
        multiprocess.MultiProcessCollector(registry)

    return Response(
        content=generate_latest(registry),
        media_type=CONTENT_TYPE_LATEST
    )
