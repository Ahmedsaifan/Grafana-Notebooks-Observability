package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestMetricsExposeRepeatableIncidentFixture(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/metrics", metricsHandler)

	response := httptest.NewRecorder()
	mux.ServeHTTP(response, httptest.NewRequest(http.MethodGet, "/metrics", nil))

	body := response.Body.String()
	for _, sample := range []string{
		`demo_incident_requests_total{scenario="payment-api-latency",phase="baseline",status="500"} 5`,
		`demo_incident_requests_total{scenario="payment-api-latency",phase="incident",status="500"} 110`,
		`demo_incident_request_duration_seconds_bucket{scenario="payment-api-latency",phase="incident",le="2"} 990`,
		`demo_incident_request_duration_seconds_count{scenario="payment-api-latency",phase="incident"} 1000`,
	} {
		if !strings.Contains(body, sample) {
			t.Errorf("metrics output missing sample %q", sample)
		}
	}
}

func TestInjectionEndpointCanDisableActiveFailures(t *testing.T) {
	mu.Lock()
	latencyMilliseconds = 0
	errorRatePercent = 100
	mu.Unlock()
	t.Cleanup(func() {
		mu.Lock()
		latencyMilliseconds = 0
		errorRatePercent = 0
		mu.Unlock()
	})

	mux := http.NewServeMux()
	mux.HandleFunc("/inject", injectHandler)
	handler := metricsMiddleware(mux)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, httptest.NewRequest(http.MethodGet, "/inject?latency_ms=0&error_rate=0", nil))

	if response.Code != http.StatusOK {
		t.Fatalf("reset request returned HTTP %d, want %d", response.Code, http.StatusOK)
	}
}
