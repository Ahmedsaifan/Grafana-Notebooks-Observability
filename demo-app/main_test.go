package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func resetMetricsForTest() {
	mu.Lock()
	defer mu.Unlock()
	requests = 0
	errors = 0
	latencyMilliseconds = 0
	errorRatePercent = 0
	incidentPhase = "baseline"
	phaseRequests = make(map[string]uint64)
	requestCounts = make(map[requestSeries]uint64)
	requestDurations = make(map[requestSeries]durationSeries)
}

func TestMetricsReportObservedIncidentTraffic(t *testing.T) {
	resetMetricsForTest()

	mux := http.NewServeMux()
	mux.HandleFunc("/", rootHandler)
	mux.HandleFunc("/metrics", metricsHandler)
	mux.HandleFunc("/inject", injectHandler)
	handler := metricsMiddleware(mux)

	injectResponse := httptest.NewRecorder()
	handler.ServeHTTP(injectResponse, httptest.NewRequest(
		http.MethodGet,
		"/inject?phase=incident&latency_ms=1&error_rate=20",
		nil,
	))
	if injectResponse.Code != http.StatusOK {
		t.Fatalf("incident setup returned HTTP %d", injectResponse.Code)
	}

	for i := 0; i < 100; i++ {
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, httptest.NewRequest(http.MethodGet, "/", nil))
		if i < 20 && response.Code != http.StatusInternalServerError {
			t.Errorf("request %d returned HTTP %d, want 500", i+1, response.Code)
		}
		if i >= 20 && response.Code != http.StatusOK {
			t.Errorf("request %d returned HTTP %d, want 200", i+1, response.Code)
		}
	}

	metricsResponse := httptest.NewRecorder()
	handler.ServeHTTP(metricsResponse, httptest.NewRequest(http.MethodGet, "/metrics", nil))
	body := metricsResponse.Body.String()
	for _, sample := range []string{
		`demo_incident_requests_total{scenario="payment-api-latency",phase="incident",status="500"} 20`,
		`demo_incident_requests_total{scenario="payment-api-latency",phase="incident",status="200"} 80`,
		`demo_incident_request_duration_seconds_count{scenario="payment-api-latency",phase="incident",status="500"} 20`,
	} {
		if !strings.Contains(body, sample) {
			t.Errorf("metrics output missing observed sample %q", sample)
		}
	}
}

func TestInjectionEndpointCanDisableActiveFailures(t *testing.T) {
	resetMetricsForTest()
	mu.Lock()
	latencyMilliseconds = 0
	errorRatePercent = 100
	incidentPhase = "incident"
	mu.Unlock()

	mux := http.NewServeMux()
	mux.HandleFunc("/inject", injectHandler)
	handler := metricsMiddleware(mux)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, httptest.NewRequest(
		http.MethodGet,
		"/inject?phase=recovery&latency_ms=0&error_rate=0",
		nil,
	))

	if response.Code != http.StatusOK {
		t.Fatalf("reset request returned HTTP %d, want %d", response.Code, http.StatusOK)
	}
	mu.Lock()
	defer mu.Unlock()
	if incidentPhase != "recovery" || errorRatePercent != 0 {
		t.Fatalf("recovery state not applied: phase=%q errorRate=%d", incidentPhase, errorRatePercent)
	}
}
