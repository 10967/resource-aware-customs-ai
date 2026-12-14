
from typing import Any

from pydantic import BaseModel, Field, ConfigDict


class PredictionRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    sample_id: str = Field(
        ...,
        min_length=1,
        description="Customs declaration identifier"
    )

    input_data: dict[str, Any] = Field(
        ...,
        description="Features required by the trained ML pipeline"
    )


class PredictionResponse(BaseModel):
    sample_id: str

    risk_class: int = Field(
        ...,
        ge=0,
        le=1,
        description="0 = non-risky, 1 = potentially risky"
    )

    risk_probability: float = Field(
        ...,
        ge=0.0,
        le=1.0
    )

    inference_time_ms: float = Field(
        ...,
        ge=0.0
    )
