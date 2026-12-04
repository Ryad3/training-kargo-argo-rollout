package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestInfoReturnsVersionAndColor(t *testing.T) {
	mux := newMux(Info{Version: "1.2.3", Color: "red", Hostname: "pod-1"}, 0)

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/info", nil))

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}
	var got Info
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.Version != "1.2.3" || got.Color != "red" || got.Hostname != "pod-1" {
		t.Fatalf("unexpected body: %+v", got)
	}
}

func TestInfoFailsWhenErrorRateIsOne(t *testing.T) {
	mux := newMux(Info{Version: "1.2.3"}, 1)

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/info", nil))

	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("status = %d, want 500", rec.Code)
	}
}

func TestEndpoints(t *testing.T) {
	mux := newMux(Info{}, 1) // probes must succeed even for a broken version
	for _, path := range []string{"/", "/healthz", "/readyz", "/metrics"} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != http.StatusOK {
			t.Errorf("GET %s: status = %d, want 200", path, rec.Code)
		}
	}
}
