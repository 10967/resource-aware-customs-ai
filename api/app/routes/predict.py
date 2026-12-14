
import logging

from fastapi import APIRouter, HTTPException

from api.app.schemas import (
    PredictionRequest,
    PredictionResponse
)

from api.app.services.inference import (
    run_inference,
    ModelNotReadyError,
    InvalidInputError
)

from api.app.monitoring.metrics import INFERENCE_DURATION


logger = logging.getLogger(__name__)

router = APIRouter()


@router.post(
    "/predict",
    response_model=PredictionResponse,
    tags=["Predictions"]
)
def predict(request: PredictionRequest):
    try:
        with INFERENCE_DURATION.time():
            result = run_inference(request.input_data)

        return PredictionResponse(
            sample_id=request.sample_id,
            **result
        )

    except ModelNotReadyError as exc:
        logger.error("Model unavailable: %s", exc)

        raise HTTPException(
            status_code=503,
            detail="Prediction model is unavailable."
        ) from exc

    except InvalidInputError as exc:
        raise HTTPException(
            status_code=422,
            detail=str(exc)
        ) from exc

    except Exception:
        logger.exception(
            "Unexpected error during customs risk inference."
        )

        raise HTTPException(
            status_code=500,
            detail="Internal inference error."
        )
