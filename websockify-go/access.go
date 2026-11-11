package main

import (
	"context"
	"net/http"
	"time"
)

const defaultAccessCheckMaxAge = 30 * time.Second

// Keep at most one check in flight. The expiry timer also runs while a check
// is blocked, so an unavailable service cannot keep the tunnel open forever.
func monitorAccess(done <-chan struct{}, interval, maxAge time.Duration, verifiedAt time.Time, check func(context.Context) (int, error), onError func(error)) int {
	if interval <= 0 {
		interval = defaultTimeout * 8 / 10
	}
	if maxAge <= 0 {
		maxAge = defaultAccessCheckMaxAge
	}
	if verifiedAt.IsZero() {
		verifiedAt = time.Now()
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	validUntil := verifiedAt.Add(maxAge)
	expiry := time.NewTimer(time.Until(validUntil))
	defer expiry.Stop()
	type result struct {
		status int
		err    error
	}
	results := make(chan result, 1)
	checking := false
	for {
		select {
		case <-done:
			return 0
		default:
		}
		if !time.Now().Before(validUntil) {
			return http.StatusServiceUnavailable
		}
		select {
		case <-done:
			return 0
		case <-expiry.C:
			return http.StatusServiceUnavailable
		case <-ticker.C:
			if !checking {
				checking = true
				go func() {
					status, err := check(ctx)
					results <- result{status, err}
				}()
			}
		case r := <-results:
			select {
			case <-done:
				return 0
			default:
			}
			if !time.Now().Before(validUntil) {
				return http.StatusServiceUnavailable
			}
			checking = false
			if r.status >= 400 && r.status < 500 {
				return r.status
			}
			if r.err == nil && r.status >= 200 && r.status < 300 {
				if !expiry.Stop() {
					return http.StatusServiceUnavailable
				}
				validUntil = time.Now().Add(maxAge)
				expiry.Reset(time.Until(validUntil))
			} else if r.err != nil {
				onError(r.err)
			}
		}
	}
}
