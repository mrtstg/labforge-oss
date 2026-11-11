package main

import (
	"context"
	"io"
	"net/http"
	"sync/atomic"
	"testing"
	"time"
)

func TestAccessMonitorExpiresOnPersistentFailures(t *testing.T) {
	for _, status := range []int{0, 302, 500} {
		t.Run(http.StatusText(status), func(t *testing.T) {
			var calls atomic.Int32
			code := monitorAccess(nil, time.Millisecond, 30*time.Millisecond, time.Now(), func(context.Context) (int, error) {
				calls.Add(1)
				if status == 0 {
					return 0, io.ErrUnexpectedEOF
				}
				return status, nil
			}, func(error) {})
			if code != 503 || calls.Load() == 0 {
				t.Fatalf("code=%d calls=%d", code, calls.Load())
			}
		})
	}
}

func TestAccessMonitorExpiresAndCancelsBlockedCheck(t *testing.T) {
	canceled := make(chan struct{})
	code := monitorAccess(nil, time.Millisecond, 30*time.Millisecond, time.Now(), func(ctx context.Context) (int, error) {
		<-ctx.Done()
		close(canceled)
		return 0, ctx.Err()
	}, func(error) {})
	if code != 503 {
		t.Fatalf("code=%d", code)
	}
	select {
	case <-canceled:
	case <-time.After(time.Second):
		t.Fatal("in-flight check not canceled")
	}
}

func TestAccessMonitorRenewsOnlyOnSuccess(t *testing.T) {
	done := make(chan struct{})
	var calls atomic.Int32
	code := monitorAccess(done, 10*time.Millisecond, 60*time.Millisecond, time.Now(), func(context.Context) (int, error) {
		n := calls.Add(1)
		if n == 10 {
			close(done)
		}
		if n%3 == 0 {
			return 0, io.ErrUnexpectedEOF
		}
		return 204, nil
	}, func(error) {})
	if code != 0 || calls.Load() != 10 {
		t.Fatalf("code=%d calls=%d", code, calls.Load())
	}
}

func TestAccessMonitorDeniesImmediately(t *testing.T) {
	for _, status := range []int{401, 403, 404} {
		code := monitorAccess(nil, time.Millisecond, time.Second, time.Now(), func(context.Context) (int, error) { return status, nil }, func(error) {})
		if code != status {
			t.Fatalf("code=%d want=%d", code, status)
		}
	}
}

func TestAccessMonitorExpiresBeforeNextCheck(t *testing.T) {
	code := monitorAccess(nil, time.Hour, time.Millisecond, time.Now(), func(context.Context) (int, error) { t.Error("unexpected check"); return 200, nil }, func(error) {})
	if code != 503 {
		t.Fatalf("code=%d", code)
	}
}

func TestAccessMonitorUsesInitialVerificationTime(t *testing.T) {
	code := monitorAccess(nil, time.Hour, time.Second, time.Now().Add(-time.Minute), func(context.Context) (int, error) { t.Error("unexpected check"); return 200, nil }, func(error) {})
	if code != 503 {
		t.Fatalf("code=%d", code)
	}
}
