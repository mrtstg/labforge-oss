package main

import (
	"bufio"
	"bytes"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"syscall"
	"testing"
)

func TestGuacamoleLogsEarlyRejectionsWithoutRequestSecrets(t *testing.T) {
	for _, tc := range []struct {
		query  string
		status int
		reason string
	}{
		{"connectionId=43", 503, "QUACD_URL is not configured"},
		{"connectionId=43&password=query-secret", 400, "only connectionId, width, height and dpi are accepted"},
	} {
		var output bytes.Buffer
		handler := &GuacamoleHandler{Logf: log.New(&output, "", 0).Printf}
		r := httptest.NewRequest("GET", "/api/guacamole?"+tc.query, nil)
		r.Header.Set("Upgrade", "websocket")
		r.Header.Set("Authorization", "Bearer header-secret")
		r.AddCookie(&http.Cookie{Name: "token", Value: "cookie-secret"})
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != tc.status {
			t.Fatalf("status=%d, want %d", w.Code, tc.status)
		}
		for _, expected := range []string{"event=guacamole_request", "event=guacamole_failed", "event=guacamole_finished", fmt.Sprintf("status=%d", tc.status), tc.reason, "request_id=1"} {
			if !strings.Contains(output.String(), expected) {
				t.Errorf("missing %q in logs: %s", expected, output.String())
			}
		}
		assertGuacamoleLogsRedacted(t, output.String(), "header-secret", "cookie-secret", "query-secret")
	}
}

func TestGuacamoleLogsHandshakeStageAndStatusWithoutCredentials(t *testing.T) {
	config, _ := mockConnectionServices(t, connectionCredentials{Protocol: "rdp", Hostname: "private-host", Port: 3389, Username: "private-user", Password: "private-password"})
	address, finished := mockGuacd(t, func(conn net.Conn) error {
		if err := expectGuac(bufio.NewReader(conn), "select", "rdp"); err != nil {
			return err
		}
		_, err := io.WriteString(conn, encodeGuac("error", "server-secret private-password", "769"))
		return err
	})
	var output bytes.Buffer
	handler := &GuacamoleHandler{
		Address: address, DeploymentURL: config.DeploymentURL,
		ServiceTokens: NewServiceTokenClient(config.Auth), httpClient: &http.Client{},
		Logf: log.New(&output, "", 0).Printf,
	}
	r := httptest.NewRequest("GET", "/api/guacamole?connectionId=43", nil)
	r.Header.Set("Upgrade", "websocket")
	r.AddCookie(&http.Cookie{Name: "token", Value: "user-token"})
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, r)
	if w.Code != 502 {
		t.Fatalf("status=%d, want 502", w.Code)
	}
	if err := <-finished; err != nil {
		t.Fatal(err)
	}
	for _, expected := range []string{"connection_id=43", "event=guacamole_credentials_start", "event=guacamole_credentials_ready", "event=guacamole_guacd_connect_start", "stage=guacd_handshake", "handshake_phase=args guacd_status=769", "status=502"} {
		if !strings.Contains(output.String(), expected) {
			t.Errorf("missing %q in logs: %s", expected, output.String())
		}
	}
	assertGuacamoleLogsRedacted(t, output.String(), "private-host", "private-user", "private-password", "server-secret", "user-token", "service-token")
}

func TestGuacamoleLogsCredentialServiceHTTPStatus(t *testing.T) {
	config, _ := mockConnectionServices(t, connectionCredentials{})
	deployment := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/access") {
			w.WriteHeader(200)
			return
		}
		w.WriteHeader(403)
		_, _ = io.WriteString(w, `{"message":"server-secret"}`)
	}))
	defer deployment.Close()
	var output bytes.Buffer
	handler := &GuacamoleHandler{
		Address: "unused:4822", DeploymentURL: deployment.URL,
		ServiceTokens: NewServiceTokenClient(config.Auth), httpClient: deployment.Client(),
		Logf: log.New(&output, "", 0).Printf,
	}
	r := httptest.NewRequest("GET", "/api/guacamole?connectionId=43", nil)
	r.Header.Set("Upgrade", "websocket")
	r.AddCookie(&http.Cookie{Name: "token", Value: "user-token"})
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, r)
	if w.Code != 403 || !strings.Contains(output.String(), "service=deployment-api upstream_status=403") {
		t.Fatalf("status=%d logs=%s", w.Code, output.String())
	}
	assertGuacamoleLogsRedacted(t, output.String(), "server-secret", "user-token", "service-token")
}

func TestGuacamoleErrorLoggingDoesNotExposeRawNetworkErrors(t *testing.T) {
	err := &net.OpError{Op: "dial", Err: fmt.Errorf("sensitive-address: %w", syscall.ECONNREFUSED)}
	if got := guacamoleErrorDetails(err); got != "reason=connection_refused" {
		t.Fatalf("unexpected details: %s", got)
	}
	assertGuacamoleLogsRedacted(t, guacamoleErrorDetails(fmt.Errorf("unknown-secret")), "unknown-secret")
}

func assertGuacamoleLogsRedacted(t *testing.T, output string, secrets ...string) {
	t.Helper()
	for _, secret := range secrets {
		if strings.Contains(output, secret) {
			t.Errorf("logs leaked %q", secret)
		}
	}
}
