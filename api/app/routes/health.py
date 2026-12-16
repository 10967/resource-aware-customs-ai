from fastapi import APIRouter
from fastapi.responses import JSONResponse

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
        return JSONResponse(
            status_code=503,
            content={
                "status": "degraded",
                "service": "customs-risk-api",
                "model_status": "unavailable"
            }
        )
