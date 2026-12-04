// Command demo-app is a tiny web application used in the Kargo / Argo Rollouts
// workshop. It shows its own version and color, exposes Prometheus metrics and
// can be configured to fail a fraction of its requests (see config.go).
package main

import (
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"log/slog"
	"math/rand/v2"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promauto"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

// version is injected at build time: -ldflags "-X main.version=1.2.3".
var version = "dev"

//go:embed index.html
var indexHTML []byte

var (
	requestsTotal = promauto.NewCounterVec(prometheus.CounterOpts{
		Name: "http_requests_total",
		Help: "Total number of HTTP requests, by handler and status code.",
	}, []string{"handler", "code"})

	requestDuration = promauto.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "http_request_duration_seconds",
		Help:    "HTTP request latency, by handler.",
		Buckets: prometheus.DefBuckets,
	}, []string{"handler"})

	buildInfo = promauto.NewGaugeVec(prometheus.GaugeOpts{
		Name: "demo_app_build_info",
		Help: "Always 1, labelled with the running version and color.",
	}, []string{"version", "color"})
)

// Info is the payload returned by /api/info.
type Info struct {
	Version  string `json:"version"`
	Color    string `json:"color"`
	Hostname string `json:"hostname"`
}

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	slog.SetDefault(logger)

	port := getenv("PORT", "8080")
	hostname, _ := os.Hostname()
	buildInfo.WithLabelValues(version, Color).Set(1)

	srv := &http.Server{
		Addr:              ":" + port,
		Handler:           newMux(Info{Version: version, Color: Color, Hostname: hostname}, ErrorRate),
		ReadHeaderTimeout: 5 * time.Second,
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	go func() {
		slog.Info("starting server", "port", port, "version", version, "color", Color, "errorRate", ErrorRate)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			slog.Error("server failed", "error", err)
			os.Exit(1)
		}
	}()

	<-ctx.Done()
	slog.Info("shutting down")
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		slog.Error("graceful shutdown failed", "error", err)
	}
}

func newMux(info Info, errorRate float64) *http.ServeMux {
	mux := http.NewServeMux()

	mux.Handle("GET /{$}", instrument("index", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		slog.Info("handling /index.html", "url", r.URL.Path)
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_, _ = w.Write(indexHTML)
	})))

	mux.Handle("GET /api/info", instrument("info", http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		slog.Info("handling /api/info request", "version", info.Version, "hostname", info.Hostname, "color", info.Color)
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Type", "application/json")
		if errorRate > 0 && rand.Float64() < errorRate {
			slog.Info("generating simulated failure", "errorRate", errorRate)
			w.WriteHeader(http.StatusInternalServerError)
			_ = json.NewEncoder(w).Encode(map[string]string{
				"error":    "simulated failure",
				"version":  info.Version,
				"hostname": info.Hostname,
			})
			return
		}
		_ = json.NewEncoder(w).Encode(info)
	})))

	// Probes always succeed on purpose: a "broken" version must still become
	// Ready, so that only the canary analysis can catch it.
	ok := func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("ok")) }
	mux.HandleFunc("GET /healthz", ok)
	mux.HandleFunc("GET /readyz", ok)

	mux.Handle("GET /metrics", promhttp.Handler())
	return mux
}

// instrument records request count and latency for a handler.
func instrument(name string, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)
		requestDuration.WithLabelValues(name).Observe(time.Since(start).Seconds())
		requestsTotal.WithLabelValues(name, strconv.Itoa(rec.status)).Inc()
	})
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (r *statusRecorder) WriteHeader(code int) {
	r.status = code
	r.ResponseWriter.WriteHeader(code)
}

func getenv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
