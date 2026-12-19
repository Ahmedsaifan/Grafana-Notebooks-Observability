package main

import (
	"fmt"
	"log"
	"math"
	"net/http"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

type requestSeries struct {
	phase  string
	status int
}

type durationSeries struct {
	count   uint64
	sum     float64
	buckets [6]uint64
}

var durationBounds = [...]float64{0.1, 0.25, 0.5, 1, 2, math.Inf(1)}

var (
	mu                  sync.Mutex
	requests            uint64
	errors              uint64
	latencyMilliseconds int
	errorRatePercent    int
	incidentPhase       = "baseline"
	phaseRequests       = make(map[string]uint64)
	requestCounts       = make(map[requestSeries]uint64)
	requestDurations    = make(map[requestSeries]durationSeries)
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
	phase := incidentPhase
	totalRequests := requests
	totalErrors := errors
	mu.Unlock()

	w.Header().Set("Content-Type", "text/html")
	fmt.Fprintf(w, `<!doctype html><title>Grafana Demo App</title><h1>Grafana Notebooks Demo</h1><p>Requests: %d</p><p>Injected errors: %d</p><p>Incident phase: %s</p><p>Latency: %dms</p><p>Error rate: %d%%</p><p>Use /inject?phase=incident&amp;latency_ms=350&amp;error_rate=10 to inject failures.</p>`, totalRequests, totalErrors, phase, delay, rate)
}

func injectHandler(w http.ResponseWriter, r *http.Request) {
	latency, err := strconv.Atoi(r.URL.Query().Get("latency_ms"))
	if err != nil || latency < 0 || latency > 5000 {
		http.Error(w, "latency_ms must be between 0 and 5000", http.StatusBadRequest)
		return
	}
	rate, err := strconv.Atoi(r.URL.Query().Get("error_rate"))
	if err != nil || rate < 0 || rate > 100 {
		http.Error(w, "error_rate must be between 0 and 100", http.StatusBadRequest)
		return
	}
	phase := r.URL.Query().Get("phase")
	if phase != "baseline" && phase != "incident" && phase != "recovery" {
		http.Error(w, "phase must be baseline, incident, or recovery", http.StatusBadRequest)
		return
	}

	mu.Lock()
	latencyMilliseconds = latency
	errorRatePercent = rate
	incidentPhase = phase
	mu.Unlock()

	w.Header().Set("Content-Type", "application/json")
	fmt.Fprintf(w, `{"phase":%q,"latency_ms":%d,"error_rate":%d}`, phase, latency, rate)
}

func metricsHandler(w http.ResponseWriter, r *http.Request) {
	mu.Lock()
	totalRequests := requests
	totalErrors := errors
	counts := make(map[requestSeries]uint64, len(requestCounts))
	for key, count := range requestCounts {
		counts[key] = count
	}
	durations := make(map[requestSeries]durationSeries, len(requestDurations))
	for key, stats := range requestDurations {
		durations[key] = stats
	}
	mu.Unlock()

	w.Header().Set("Content-Type", "text/plain; version=0.0.4")
	fmt.Fprint(w, `# HELP demo_requests_total Total HTTP requests handled by this instance.
# TYPE demo_requests_total counter
`)
	fmt.Fprintf(w, "demo_requests_total %d\n", totalRequests)
	fmt.Fprint(w, `# HELP demo_errors_total Total injected HTTP errors handled by this instance.
# TYPE demo_errors_total counter
`)
	fmt.Fprintf(w, "demo_errors_total %d\n", totalErrors)
	fmt.Fprint(w, `# HELP demo_incident_requests_total Observed HTTP request count by phase and status during the payment API incident exercise.
# TYPE demo_incident_requests_total counter
`)
	writeRequestCounts(w, counts)
	fmt.Fprint(w, `# HELP demo_incident_request_duration_seconds Observed HTTP request duration by phase and status during the payment API incident exercise.
# TYPE demo_incident_request_duration_seconds histogram
`)
	writeRequestDurations(w, durations)
}

func writeRequestCounts(w http.ResponseWriter, counts map[requestSeries]uint64) {
	keys := make([]requestSeries, 0, len(counts))
	for key := range counts {
		keys = append(keys, key)
	}
	sort.Slice(keys, func(i, j int) bool {
		if keys[i].phase != keys[j].phase {
			return keys[i].phase < keys[j].phase
		}
		return keys[i].status < keys[j].status
	})
	for _, key := range keys {
		fmt.Fprintf(w, "demo_incident_requests_total{scenario=\"payment-api-latency\",phase=%q,status=%q} %d\n",
			key.phase, strconv.Itoa(key.status), counts[key])
	}
}

func writeRequestDurations(w http.ResponseWriter, durations map[requestSeries]durationSeries) {
	keys := make([]requestSeries, 0, len(durations))
	for key := range durations {
		keys = append(keys, key)
	}
	sort.Slice(keys, func(i, j int) bool {
		if keys[i].phase != keys[j].phase {
			return keys[i].phase < keys[j].phase
		}
		return keys[i].status < keys[j].status
	})
	for _, key := range keys {
		labels := fmt.Sprintf("scenario=\"payment-api-latency\",phase=%q,status=%q", key.phase, strconv.Itoa(key.status))
		stats := durations[key]
		for i, bound := range durationBounds {
			le := strconv.FormatFloat(bound, 'f', -1, 64)
			if i == len(durationBounds)-1 {
				le = "+Inf"
			}
			fmt.Fprintf(w, "demo_incident_request_duration_seconds_bucket{%s,le=%q} %d\n", labels, le, stats.buckets[i])
		}
		fmt.Fprintf(w, "demo_incident_request_duration_seconds_sum{%s} %g\n", labels, stats.sum)
		fmt.Fprintf(w, "demo_incident_request_duration_seconds_count{%s} %d\n", labels, stats.count)
	}
}

func recordRequest(phase string, status int, duration time.Duration) {
	key := requestSeries{phase: phase, status: status}
	seconds := duration.Seconds()

	mu.Lock()
	requestCounts[key]++
	stats := requestDurations[key]
	stats.count++
	stats.sum += seconds
	for i, bound := range durationBounds {
		if seconds <= bound {
			stats.buckets[i]++
		}
	}
	requestDurations[key] = stats
	mu.Unlock()
}

func metricsMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/metrics" || r.URL.Path == "/healthz" || r.URL.Path == "/inject" {
			next.ServeHTTP(w, r)
			return
		}
		mu.Lock()
		requests++
		phaseRequests[incidentPhase]++
		phaseRequestNumber := phaseRequests[incidentPhase]
		phase := incidentPhase
		delay := latencyMilliseconds
		rate := errorRatePercent
		mu.Unlock()

		start := time.Now()
		if delay > 0 {
			time.Sleep(time.Duration(delay) * time.Millisecond)
		}

		if rate > 0 && int((phaseRequestNumber-1)%100) < rate {
			mu.Lock()
			errors++
			mu.Unlock()
			recordRequest(phase, http.StatusInternalServerError, time.Since(start))
			http.Error(w, "injected error", http.StatusInternalServerError)
			return
		}
		next.ServeHTTP(w, r)
		recordRequest(phase, http.StatusOK, time.Since(start))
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
