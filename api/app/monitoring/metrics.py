from prometheus_client import Counter, Histogram


HTTP_REQUESTS = Counter(
    "http_requests_total",
    "Total number of HTTP requests",
    ["method", "endpoint", "status_code"]
)


HTTP_REQUEST_ERRORS = Counter(
    "http_requests_errors_total",
    "Total number of HTTP requests resulting in an error",
    ["method", "endpoint", "status_code"]
)


HTTP_REQUEST_DURATION = Histogram(
    "http_request_duration_seconds",
    "Total HTTP request duration",
    ["method", "endpoint"]
)


INFERENCE_DURATION = Histogram(
    "inference_duration_seconds",
    "Time spent executing the ML inference"
)