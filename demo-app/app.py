#!/usr/bin/env python3
"""demo-app: a tiny HTTP service for the incident lab. Standard library only.

Modes (first CLI argument):
  serve     HTTP server on :8080 exposing /, /work, /healthz and Prometheus /metrics (default)
  loadgen   steady background traffic against the server, so metrics always have data

Fault injection is chosen at start-up through environment variables, so a fault survives
container restarts (which is what makes the memory leak end in CrashLoopBackOff):

  FAULT_MODE=none            healthy (default)
  FAULT_MODE=memory_leak     allocate and hold LEAK_MB_PER_SEC MiB every second -> OOMKilled
  FAULT_MODE=errors_latency  add ~LATENCY_MS (+/- LATENCY_JITTER_MS) to each request and
                             return HTTP 500 for a fraction ERROR_RATE of requests
"""
import json
import os
import random
import signal
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.getenv("PORT", "8080"))
FAULT_MODE = os.getenv("FAULT_MODE", "none")
LEAK_MB_PER_SEC = int(os.getenv("LEAK_MB_PER_SEC", "2"))
ERROR_RATE = float(os.getenv("ERROR_RATE", "0.4"))
LATENCY_MS = float(os.getenv("LATENCY_MS", "800"))
LATENCY_JITTER_MS = float(os.getenv("LATENCY_JITTER_MS", "300"))

VALID_MODES = ("none", "memory_leak", "errors_latency")
KNOWN_PATHS = ("/", "/work")  # anything else is labelled "other" to bound label cardinality
# Probe endpoints, never counted in metrics. Kubernetes uses /healthz; Cloud Run reserves paths
# ending in "z" at its frontend (public requests to /healthz never reach the container), so
# Cloud Run probes and smoke tests use /health.
HEALTH_PATHS = ("/health", "/healthz")
BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0)

START_TIME = time.time()
_lock = threading.Lock()
_requests = {}  # (method, path, status) -> count
_hist = {}      # path -> {"b": per-bucket counts, "sum": float, "count": int}
_leak = []      # holds leaked memory so it is never garbage collected


def log(event, **fields):
    print(json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "event": event, **fields}), flush=True)


# ---------------------------------------------------------------- metrics

def observe(method, path, status, seconds):
    with _lock:
        key = (method, path, str(status))
        _requests[key] = _requests.get(key, 0) + 1
        h = _hist.setdefault(path, {"b": [0] * len(BUCKETS), "sum": 0.0, "count": 0})
        for i, upper in enumerate(BUCKETS):
            if seconds <= upper:
                h["b"][i] += 1
                break
        h["sum"] += seconds
        h["count"] += 1


def rss_bytes():
    try:
        with open("/proc/self/status") as f:
            for line in f:
                if line.startswith("VmRSS:"):
                    return int(line.split()[1]) * 1024
    except OSError:
        pass
    return 0


def memory_limit_bytes():
    for p in ("/sys/fs/cgroup/memory.max", "/sys/fs/cgroup/memory/memory.limit_in_bytes"):
        try:
            with open(p) as f:
                v = f.read().strip()
        except OSError:
            continue
        if v.isdigit() and int(v) < (1 << 60):
            return int(v)
    return 0


def render_metrics():
    with _lock:
        reqs = sorted(_requests.items())
        hists = {p: (list(h["b"]), h["sum"], h["count"]) for p, h in _hist.items()}
    out = [
        "# HELP http_requests_total Total HTTP requests handled.",
        "# TYPE http_requests_total counter",
    ]
    for (method, path, status), n in reqs:
        out.append(f'http_requests_total{{method="{method}",path="{path}",status="{status}"}} {n}')
    out += [
        "# HELP http_request_duration_seconds HTTP request latency in seconds.",
        "# TYPE http_request_duration_seconds histogram",
    ]
    for path, (buckets, total, count) in sorted(hists.items()):
        cumulative = 0
        for upper, n in zip(BUCKETS, buckets):
            cumulative += n
            out.append(f'http_request_duration_seconds_bucket{{path="{path}",le="{upper:g}"}} {cumulative}')
        out.append(f'http_request_duration_seconds_bucket{{path="{path}",le="+Inf"}} {count}')
        out.append(f'http_request_duration_seconds_sum{{path="{path}"}} {total}')
        out.append(f'http_request_duration_seconds_count{{path="{path}"}} {count}')
    out += [
        "# HELP process_resident_memory_bytes Resident memory size in bytes.",
        "# TYPE process_resident_memory_bytes gauge",
        f"process_resident_memory_bytes {rss_bytes()}",
        "# HELP process_start_time_seconds Start time of the process since the unix epoch.",
        "# TYPE process_start_time_seconds gauge",
        f"process_start_time_seconds {START_TIME}",
        "# HELP demo_app_memory_limit_bytes Container memory limit from the cgroup (0 if unlimited).",
        "# TYPE demo_app_memory_limit_bytes gauge",
        f"demo_app_memory_limit_bytes {memory_limit_bytes()}",
        "# HELP demo_app_fault_active 1 for the fault mode this process was started with.",
        "# TYPE demo_app_fault_active gauge",
    ]
    for mode in VALID_MODES:
        out.append(f'demo_app_fault_active{{mode="{mode}"}} {1 if mode == FAULT_MODE else 0}')
    return "\n".join(out) + "\n"


# ---------------------------------------------------------------- server

def simulate(path):
    """Returns (status, body) for an application request, applying any injected fault."""
    time.sleep(random.uniform(0.005, 0.05))  # healthy baseline work
    if FAULT_MODE == "errors_latency":
        time.sleep(max(0.0, random.gauss(LATENCY_MS, LATENCY_JITTER_MS)) / 1000.0)
        if random.random() < ERROR_RATE:
            return 500, "internal error (injected)\n"
    if path not in KNOWN_PATHS:
        return 404, "not found\n"
    return 200, "ok\n"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "demo-app"

    def log_message(self, *args):  # per-request access logs would drown the signal
        pass

    def _send(self, code, body, ctype="text/plain; charset=utf-8"):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path in HEALTH_PATHS:  # probes are not counted in request metrics
            return self._send(200, "ok\n")
        if path == "/metrics":
            return self._send(200, render_metrics(), "text/plain; version=0.0.4; charset=utf-8")
        start = time.perf_counter()
        status, body = simulate(path)
        self._send(status, body)
        observe("GET", path if path in KNOWN_PATHS else "other", status, time.perf_counter() - start)
        if status >= 500:
            log("request_failed", path=path, status=status)


def leak_loop():
    chunk = LEAK_MB_PER_SEC * 1024 * 1024
    while True:
        _leak.append(b"\x01" * chunk)  # fills the pages, so they count towards RSS
        log("leak", held_mb=len(_leak) * LEAK_MB_PER_SEC, rss_mb=rss_bytes() // (1024 * 1024))
        time.sleep(1)


def serve():
    log("start", mode="serve", fault_mode=FAULT_MODE, port=PORT, memory_limit_bytes=memory_limit_bytes())
    if FAULT_MODE == "memory_leak":
        threading.Thread(target=leak_loop, daemon=True).start()
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    server.daemon_threads = True
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=server.shutdown).start())
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    server.server_close()


# ---------------------------------------------------------------- load generator

def loadgen():
    target = os.getenv("TARGET_URL", "http://demo-app.workloads.svc.cluster.local:8080").rstrip("/")
    rate = float(os.getenv("RATE_RPS", "10"))
    workers = int(os.getenv("WORKERS", "4"))
    pause = workers / rate  # each worker sleeps so the total is roughly RATE_RPS
    log("start", mode="loadgen", target=target, rate_rps=rate, workers=workers)

    def worker():
        while True:
            path = "/work" if random.random() < 0.8 else "/"
            try:
                with urllib.request.urlopen(target + path, timeout=10) as resp:
                    resp.read()
            except urllib.error.HTTPError:
                pass  # 5xx is expected during Scenario B; the server records it
            except OSError:
                time.sleep(1)  # target down (e.g. during Scenario A)
            time.sleep(pause)

    for _ in range(workers):
        threading.Thread(target=worker, daemon=True).start()
    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    try:
        stop.wait()
    except KeyboardInterrupt:
        pass


def main():
    if FAULT_MODE not in VALID_MODES:
        sys.exit(f"invalid FAULT_MODE={FAULT_MODE!r}; expected one of {VALID_MODES}")
    mode = sys.argv[1] if len(sys.argv) > 1 else "serve"
    if mode == "serve":
        serve()
    elif mode == "loadgen":
        loadgen()
    else:
        sys.exit(f"unknown mode {mode!r}; expected serve or loadgen")


if __name__ == "__main__":
    main()
