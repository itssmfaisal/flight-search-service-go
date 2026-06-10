package handler

import (
	"context"
	"fmt"
	"io"
	"math"
	"net/http"
	"sort"
	"sync"
	"time"

	"flight-search-service-go/internal/sabre"

	"github.com/gin-gonic/gin"
)

// targets are the time= values fanned out concurrently, matching the PHP demo.
var targets = []int{10, 15, 8, 12}

// Result is one upstream call's outcome in the aggregated response.
type Result struct {
	Request            string        `json:"request"`
	Message            string        `json:"message"`
	CompletedAtSeconds float64       `json:"completed_at_seconds"`
	Summary            sabre.Summary `json:"summary"`
}

// TestHandler fans out concurrent requests to the upstream /test endpoint.
type TestHandler struct {
	baseURL string
	client  *http.Client
}

// NewTestHandler builds a handler pointed at the given upstream base URL.
func NewTestHandler(baseURL string, timeout time.Duration) *TestHandler {
	return &TestHandler{
		baseURL: baseURL,
		client:  &http.Client{Timeout: timeout},
	}
}

// Index issues all upstream requests concurrently (the Guzzle Utils::settle
// equivalent), then returns the results sorted by time.
func (h *TestHandler) Index(c *gin.Context) {
	start := time.Now()

	results := make(map[int]Result, len(targets))
	var mu sync.Mutex
	var wg sync.WaitGroup

	for _, t := range targets {
		wg.Add(1)
		go func(t int) {
			defer wg.Done()

			summary, err := h.fetch(c.Request.Context(), t)
			completedAt := time.Since(start).Seconds()

			res := Result{
				Request:            fmt.Sprintf("time=%ds", t),
				Message:            fmt.Sprintf("time=%ds completed after %.2f second", t, completedAt),
				CompletedAtSeconds: round2(completedAt),
				Summary:            summary,
			}
			if err != nil {
				res.Message = fmt.Sprintf("time=%ds failed after %.2f second: %v", t, completedAt, err)
			}

			mu.Lock()
			results[t] = res
			mu.Unlock()
		}(t)
	}

	wg.Wait()

	keys := make([]int, 0, len(results))
	for k := range results {
		keys = append(keys, k)
	}
	sort.Ints(keys)

	ordered := make([]Result, 0, len(keys))
	for _, k := range keys {
		ordered = append(ordered, results[k])
	}

	c.JSON(http.StatusOK, gin.H{
		"total_elapsed_seconds": round2(time.Since(start).Seconds()),
		"results":               ordered,
	})
}

// fetch calls the upstream endpoint for a single time value and parses it.
func (h *TestHandler) fetch(ctx context.Context, t int) (sabre.Summary, error) {
	url := fmt.Sprintf("%s/test?time=%d", h.baseURL, t)

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return sabre.Summary{}, err
	}

	resp, err := h.client.Do(req)
	if err != nil {
		return sabre.Summary{}, err
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return sabre.Summary{}, err
	}

	return sabre.Parse(body), nil
}

func round2(f float64) float64 {
	return math.Round(f*100) / 100
}
