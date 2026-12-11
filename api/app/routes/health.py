from fastapi import APIRouter

from api.app.services.inference import (
    load_model_package,
    ModelNotReadyError
)


router = APIRouter()


@router.get("/health", tags=["Health"])
def health_check():

    try:
        load_model_package()

        return {
            "status": "healthy",
            "service": "customs-risk-api",
            "model_status": "loaded"
        }

    except ModelNotReadyError:
        return {
            "status": "degraded",
            "service": "customs-risk-api",
            "model_status": "unavailable"
        }