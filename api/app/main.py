
from fastapi import FastAPI
from api.app.routes.health import router as health_router

app = FastAPI(
    title="Customs Risk Analysis API",
    description="REST API for customs risk prediction",
    version="1.0.0"
)

app.include_router(health_router)


@app.get("/")
def root():
    return {
        "message": "Customs Risk Analysis API is running"
    }
