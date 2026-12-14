# MOCK API image (default, SERVICE_IMAGE=mock). The real API (api/ +
# models/model.joblib) is built by Dockerfile.real with the same settings.
# Build context: repository root (see compose.images.yml).
# Ignore rules: infrastructure/Dockerfile.dockerignore.

FROM python:3.11-slim

# Python environment configuration
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Working directory
WORKDIR /app

# Install curl for healthcheck
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl \
    && rm -rf /var/lib/apt/lists/*

# Install dependencies first
COPY infrastructure/mock-api/requirements.txt .

RUN pip install --no-cache-dir -r requirements.txt

# Copy application files (mock only; the real API is in Dockerfile.real)
COPY infrastructure/mock-api/ .

# Create a non-root user
RUN useradd --create-home appuser

USER appuser

# Prometheus multiprocess mode: shared metrics dir for all Uvicorn workers
# (declared after pip install so it does not invalidate the dependency cache)
ENV PROMETHEUS_MULTIPROC_DIR=/tmp/prometheus_multiproc

# Expose API port
EXPOSE 8000

# Docker healthcheck
HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
    CMD curl -fs http://localhost:8000/health || exit 1

# Reset the Prometheus multiprocess dir (stale files from a previous run would
# corrupt the counters), then start Uvicorn
CMD ["sh", "-c", "rm -rf \"$PROMETHEUS_MULTIPROC_DIR\" && mkdir -p \"$PROMETHEUS_MULTIPROC_DIR\" && exec uvicorn main:app --host 0.0.0.0 --port 8000 --workers ${UVICORN_WORKERS:-2}"]
