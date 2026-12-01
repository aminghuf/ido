"""demo-app: minimal HTTP workload for autoscaling experiments (HPA / IDO / KEDA)."""
import asyncio
import hashlib
import socket
import time
from contextlib import asynccontextmanager

import anyio.to_thread
from fastapi import FastAPI, Query, Request, Response
from fastapi.responses import PlainTextResponse
from prometheus_client import CONTENT_TYPE_LATEST, Gauge, Histogram, generate_latest

DEFAULT_ITER = 20_000
MAX_ITER = 5_000_000
MAX_SLEEP_MS = 10_000
# Concurrent /work requests; the rest queue (and the wait counts in the latency metric).
# The default of 40 threads starves the event loop under overload, so probes time out.
WORK_THREADS = 4
# Queued longer than this -> 503. Well below the k6 request timeout (10 s), otherwise requests
# finish just after the client gave up and overload goodput drops to zero. Also bounds the queue,
# which would otherwise grow until the pod is OOMKilled. Keep identical for every autoscaler.
QUEUE_TIMEOUT_S = 2

REQ_DURATION = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency in seconds.",
    ["path", "method", "code"],
    # 0.2 must stay a boundary: it is the SLO (P99 < 200 ms), so compliance is counted exactly.
    # Dense at 10-50 ms (normal load) and 100-500 ms (around the SLO) to limit interpolation error.
    buckets=(.005, .01, .015, .02, .025, .03, .04, .05, .075, .1, .15, .2,
             .25, .3, .4, .5, .75, 1, 1.5, 2.5, 5, 10),
)
IN_FLIGHT = Gauge("http_requests_in_flight", "Requests currently being served.")

# Only these paths are measured: probes/metrics don't skew latency,
# and unknown paths can't explode label cardinality.
INSTRUMENTED = {"/", "/work"}

state = {"ready": False}
work_slots = asyncio.Semaphore(WORK_THREADS)  # FIFO queue for /work


@asynccontextmanager
async def lifespan(_: FastAPI):
    state["ready"] = True
    yield
    state["ready"] = False  # shutting down


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


@app.middleware("http")
async def metrics_middleware(request: Request, call_next):
    path = request.url.path
    if path not in INSTRUMENTED:
        return await call_next(request)
    IN_FLIGHT.inc()
    start = time.perf_counter()
    code = 500
    try:
        response = await call_next(request)
        code = response.status_code
        return response
    finally:
        REQ_DURATION.labels(path, request.method, str(code)).observe(time.perf_counter() - start)
        IN_FLIGHT.dec()


def burn(iterations: int) -> str:
    """FIXED amount of CPU work (not a fixed duration): latency rises under throttling."""
    digest = b"ido"
    for _ in range(iterations):
        digest = hashlib.sha256(digest).digest()
    return digest[:8].hex()


@app.get("/", response_class=PlainTextResponse)
def root():
    return f"hello world from {socket.gethostname()}\n"


def do_work(iterations: int, sleep_ms: int) -> str:
    out = burn(iterations)
    if sleep_ms:
        time.sleep(sleep_ms / 1000)  # simulated I/O
    return out


# The work runs in a thread, at most WORK_THREADS at a time. Probes and /metrics are async,
# so they run on the event loop and never queue behind /work.
@app.get("/work", response_class=PlainTextResponse)
async def work(
    iter: int = Query(DEFAULT_ITER, ge=0, le=MAX_ITER),
    sleep_ms: int = Query(0, ge=0, le=MAX_SLEEP_MS),
):
    try:
        async with asyncio.timeout(QUEUE_TIMEOUT_S):
            await work_slots.acquire()
    except TimeoutError:
        return PlainTextResponse("queue timeout\n", status_code=503)
    try:
        out = await anyio.to_thread.run_sync(do_work, iter, sleep_ms)
    finally:
        work_slots.release()
    return f"ok iter={iter} sleep_ms={sleep_ms} hash={out}\n"


@app.get("/healthz", response_class=PlainTextResponse)
async def healthz():
    """Liveness: process is up."""
    return "ok\n"


@app.get("/readyz", response_class=PlainTextResponse)
async def readyz(response: Response):
    """Readiness: 503 once shutdown starts."""
    if not state["ready"]:
        response.status_code = 503
        return "not ready\n"
    return "ready\n"


@app.get("/metrics")
async def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)