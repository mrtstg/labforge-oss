package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestSameOrigin(t *testing.T) {
	for _, tc := range []struct {
		name, host string
		origins    []string
		want       bool
	}{
		{"native", "lab.example", nil, true},
		{"https", "lab.example", []string{"https://lab.example"}, true},
		{"http", "lab.example", []string{"http://lab.example"}, true},
		{"case", "lab.example", []string{"https://LAB.EXAMPLE"}, true},
		{"port", "lab.example:8443", []string{"https://lab.example:8443"}, true},
		{"ipv6", "[::1]:8443", []string{"https://[::1]:8443"}, true},
		{"external", "lab.example", []string{"https://evil.example"}, false},
		{"subdomain", "lab.example", []string{"https://evil.lab.example"}, false},
		{"wrong port", "lab.example", []string{"https://lab.example:8443"}, false},
		{"opaque", "lab.example", []string{"null"}, false},
		{"empty", "lab.example", []string{""}, false},
		{"userinfo", "lab.example", []string{"https://evil@lab.example"}, false},
		{"path", "lab.example", []string{"https://lab.example/path"}, false},
		{"query", "lab.example", []string{"https://lab.example?x=1"}, false},
		{"fragment", "lab.example", []string{"https://lab.example#x"}, false},
		{"scheme", "lab.example", []string{"file://lab.example"}, false},
		{"multiple", "lab.example", []string{"https://lab.example", "https://evil.example"}, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest("GET", "http://"+tc.host+"/", nil)
			if tc.origins != nil {
				req.Header["Origin"] = tc.origins
			}
			req.Header.Set("X-Forwarded-Host", "evil.example")
			if got := sameOrigin(req); got != tc.want {
				t.Fatalf("got %t, want %t", got, tc.want)
			}
		})
	}
}

func TestOriginRejectedBeforeBackendAccess(t *testing.T) {
	for _, tc := range []struct {
		name, path string
		handler    http.Handler
	}{
		{"guacamole", "/api/guacamole?connectionId=43", &GuacamoleHandler{}},
		{"vnc", "/?token=1001", &WebsocketVncProxyHandler{}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest("GET", "https://lab.example"+tc.path, nil)
			req.Header.Set("Upgrade", "websocket")
			req.Header.Set("Origin", "https://evil.example")
			req.AddCookie(&http.Cookie{Name: "token", Value: "user-token"})
			rec := httptest.NewRecorder()
			// No clients configured: consulting any backend here would panic.
			tc.handler.ServeHTTP(rec, req)
			if rec.Code != 403 {
				t.Fatalf("status=%d", rec.Code)
			}
		})
	}
}

func TestSameOriginStillRequiresAuthentication(t *testing.T) {
	for _, tc := range []struct {
		path    string
		handler http.Handler
	}{
		{"/api/guacamole?connectionId=43", &GuacamoleHandler{}},
		{"/?token=1001", &WebsocketVncProxyHandler{}},
	} {
		req := httptest.NewRequest("GET", "https://lab.example"+tc.path, nil)
		req.Header.Set("Upgrade", "websocket")
		req.Header.Set("Origin", "https://lab.example")
		rec := httptest.NewRecorder()
		tc.handler.ServeHTTP(rec, req)
		if rec.Code != 401 {
			t.Fatalf("unauthenticated status=%d", rec.Code)
		}
	}
}
