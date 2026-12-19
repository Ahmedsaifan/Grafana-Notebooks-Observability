package main

import (
	"fmt"
	"log"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

var (
	mu                  sync.Mutex
	requests            uint64
	errors              uint64
	latencyMilliseconds int
	errorRatePercent    int
)

func healthHandler(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	fmt.Fprint(w, `{"status":"ok"}`)
}

func rootHandler(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		http.NotFound(w, r)
		return
	}

	mu.Lock()
	delay := latencyMilliseconds
	rate := errorRatePercent
	totalRequests := requests
	totalErrors := errors
	mu.Unlock()

	w.Header().Set("Content-Type", "text/html")
	fmt.Fprintf(w, `<!doctype html><title>Grafana Demo App</title><h1>Grafana Notebooks Demo</h1><p>Requests: %d</p><p>Injected errors: %d</p><p>Latency: %dms</p><p>Error rate: %d%%</p><p>Use /inject?latency_ms=500&amp;error_rate=10 to inject failures.</p>`, totalRequests, totalErrors, delay, rate)
}

func injectHandler(w http.ResponseWriter, r *http.Request) {
	latency, _ := strconv.Atoi(r.URL.Query().Get("latency_ms"))
	rate, _ := strconv.Atoi(r.URL.Query().Get("error_rate"))
	if latency < 0 {
		latency = 0
	}
	if rate < 0 {
		rate = 0
	}
	if rate > 100 {
		rate = 100
	}

	mu.Lock()
	latencyMilliseconds = latency
	errorRatePercent = rate
	mu.Unlock()

	w.Header().Set("Content-Type", "application/json")
	fmt.Fprintf(w, `{"latency_ms":%d,"error_rate":%d}`, latency, rate)
}

func metricsHandler(w http.ResponseWriter, r *http.Request) {
	mu.Lock()
	totalRequests := requests
	totalErrors := errors
	mu.Unlock()

	w.Header().Set("Content-Type", "text/plain; version=0.0.4")
	fmt.Fprintf(w, "# HELP demo_requests_total Total HTTP requests.\n")
	fmt.Fprintf(w, "# TYPE demo_requests_total counter\ndemo_requests_total %d\n", totalRequests)
	fmt.Fprintf(w, "# HELP demo_errors_total Total injected HTTP errors.\n")
	fmt.Fprintf(w, "# TYPE demo_errors_total counter\ndemo_errors_total %d\n", totalErrors)
}

func metricsMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/metrics" || r.URL.Path == "/healthz" {
			next.ServeHTTP(w, r)
			return
		}
		mu.Lock()
		requests++
		mu.Unlock()

		mu.Lock()
		delay := latencyMilliseconds
		rate := errorRatePercent
		mu.Unlock()

		if delay > 0 {
			time.Sleep(time.Duration(delay) * time.Millisecond)
		}

		mu.Lock()
		if rate > 0 && int(requests%100) < rate {
			errors++
			mu.Unlock()
			http.Error(w, "injected error", http.StatusInternalServerError)
			return
		}
		mu.Unlock()
		next.ServeHTTP(w, r)
	})
}

func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", healthHandler)
	mux.HandleFunc("/metrics", metricsHandler)
	mux.HandleFunc("/inject", injectHandler)
	mux.HandleFunc("/", rootHandler)

	port := strings.TrimSpace(os.Getenv("PORT"))
	if port == "" {
		port = "8080"
	}
	log.Printf("demo app listening on port %s", port)
	log.Fatal(http.ListenAndServe(":"+port, metricsMiddleware(mux)))
}
