package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestGuacamoleChecksAccessBeforeCredentials(t *testing.T) {
	for _, status := range []int{401, 403, 404, 429, 500} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			config, _ := mockConnectionServices(t, connectionCredentials{})
			var credentialRequests atomic.Int32
			deployment := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path != "/api/deployment/connections/43/access" {
					credentialRequests.Add(1)
				}
				if r.Header.Get("Authorization") != "Bearer service-token" || r.Header.Get("X-USER-TOKEN") != "user-token" {
					t.Error("wrong service/user token headers")
				}
				w.WriteHeader(status)
			}))
			defer deployment.Close()
			config.DeploymentURL = deployment.URL
			config.GuacdAddress = "must-not-be-contacted:4822"
			r := httptest.NewRequest("GET", "/api/guacamole?connectionId=43", nil)
			r.Header.Set("Upgrade", "websocket")
			r.AddCookie(&http.Cookie{Name: "token", Value: "user-token"})
			w := httptest.NewRecorder()
			gatewayHandler(http.NotFoundHandler(), config, NewServiceTokenClient(config.Auth)).ServeHTTP(w, r)
			want := status
			if status >= 500 {
				want = 502
			}
			if w.Code != want || credentialRequests.Load() != 0 {
				t.Fatalf("status=%d want=%d credential requests=%d", w.Code, want, credentialRequests.Load())
			}
		})
	}
}

func TestGuacamolePeriodicAccessRevocationClosesBothLegs(t *testing.T) {
	for _, deniedStatus := range []int{403, 404, 500} {
		t.Run(fmt.Sprint(deniedStatus), func(t *testing.T) {
			config, _ := mockConnectionServices(t, connectionCredentials{})
			var accessRequests, credentialRequests atomic.Int32
			deployment := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Header.Get("Authorization") != "Bearer service-token" || r.Header.Get("X-USER-TOKEN") != "user-token" {
					t.Error("periodic request lost service/user token headers")
				}
				switch r.URL.Path {
				case "/api/deployment/connections/43/access":
					switch accessRequests.Add(1) {
					case 1, 3: // initial access, then recovery after a temporary failure
						w.WriteHeader(200)
					case 2:
						w.WriteHeader(500)
					default:
						w.WriteHeader(deniedStatus)
					}
				case "/api/deployment/connections/43/credentials":
					credentialRequests.Add(1)
					_ = json.NewEncoder(w).Encode(connectionCredentials{Protocol: "rdp", Hostname: "desktop", Port: 3389})
				default:
					t.Errorf("unexpected request: %s", r.URL.Path)
					w.WriteHeader(404)
				}
			}))
			defer deployment.Close()
			address, daemonDone := mockGuacd(t, guacdWaitForTunnelClose)
			config.DeploymentURL, config.GuacdAddress = deployment.URL, address
			mux := gatewayHandler(http.NotFoundHandler(), config, NewServiceTokenClient(config.Auth))
			handler, _ := mux.(*http.ServeMux).Handler(httptest.NewRequest("GET", "/api/guacamole", nil))
			handler.(*GuacamoleHandler).AccessCheckInterval = 20 * time.Millisecond
			handler.(*GuacamoleHandler).AccessCheckMaxAge = 150 * time.Millisecond
			handlerDone := make(chan struct{})
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				defer close(handlerDone)
				mux.ServeHTTP(w, r)
			}))
			defer server.Close()
			ws := dialGuacamoleTestWebsocket(t, server.URL)
			ws.SetTimeout(2 * time.Second)
			reader := bufio.NewReader(&guacWebsocketReader{ws: ws})
			if err := expectGuac(reader, "", "access-session"); err != nil {
				t.Fatal(err)
			}
			if err := expectGuac(reader, "name", "Desktop"); err != nil {
				t.Fatal(err)
			}
			wantReason := "771"
			if deniedStatus >= 500 {
				wantReason = "519"
			}
			instruction, err := readGuac(reader, 4096)
			if err == nil {
				if len(instruction) != 3 || instruction[0] != "error" || instruction[2] != wantReason {
					t.Fatalf("expected access error, got %q", instruction)
				}
				_, err = readGuac(reader, 4096)
			}
			if err == nil {
				t.Fatal("browser WebSocket remained open after revocation")
			}
			select {
			case <-handlerDone:
			case <-time.After(2 * time.Second):
				t.Fatal("tunnel did not stop after revocation")
			}
			if err := <-daemonDone; err != nil {
				t.Fatal(err)
			}
			if (deniedStatus < 500 && accessRequests.Load() != 4) || accessRequests.Load() < 4 || credentialRequests.Load() != 1 {
				t.Fatalf("access=%d credentials=%d", accessRequests.Load(), credentialRequests.Load())
			}
			// The monitor must not keep querying after the tunnel has closed.
			requestsAtClose := accessRequests.Load()
			time.Sleep(60 * time.Millisecond)
			if accessRequests.Load() != requestsAtClose {
				t.Fatal("access checks continued after closure")
			}
		})
	}
}

func guacdWaitForTunnelClose(conn net.Conn) error {
	r := bufio.NewReader(conn)
	if err := expectGuac(r, "select", "rdp"); err != nil {
		return err
	}
	_, _ = io.WriteString(conn, encodeGuac("args", "VERSION_1_5_0", "hostname", "port"))
	for _, expected := range [][]string{
		{"size", "1024", "768", "96"}, {"audio"}, {"video"}, {"image", "image/png", "image/jpeg"},
		{"connect", "VERSION_1_5_0", "desktop", "3389"},
	} {
		if err := expectGuac(r, expected...); err != nil {
			return err
		}
	}
	_, _ = io.WriteString(conn, encodeGuac("ready", "access-session")+encodeGuac("name", "Desktop"))
	if _, err := r.ReadByte(); err != io.EOF {
		return fmt.Errorf("guacd connection not closed cleanly: %v", err)
	}
	return nil
}

func TestGuacamoleAccessCheckRefreshesServiceToken(t *testing.T) {
	var grants, requests atomic.Int32
	auth := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewEncoder(w).Encode(authGrantResponse{AccessToken: fmt.Sprintf("service-%d", grants.Add(1)), ExpiresIn: 300})
	}))
	defer auth.Close()
	deployment := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		if r.URL.Path != "/api/deployment/connections/43/access" || r.Header.Get("X-USER-TOKEN") != "user-token" {
			t.Error("invalid access request")
		}
		if r.Header.Get("Authorization") == "Bearer service-1" {
			w.WriteHeader(401)
			return
		}
		if r.Header.Get("Authorization") != "Bearer service-2" {
			t.Error("rejected service token was not refreshed")
		}
		w.WriteHeader(204)
	}))
	defer deployment.Close()
	h := &GuacamoleHandler{DeploymentURL: deployment.URL, ServiceTokens: newTestServiceTokenClient(auth.URL), httpClient: deployment.Client()}
	status, err := h.checkConnectionAccess(context.Background(), 43, "user-token")
	if err != nil || status != 204 || grants.Load() != 2 || requests.Load() != 2 {
		t.Fatalf("status=%d err=%v grants=%d requests=%d", status, err, grants.Load(), requests.Load())
	}
}

func TestGuacamoleAccessMonitorCancelsInflightRequest(t *testing.T) {
	config, _ := mockConnectionServices(t, connectionCredentials{})
	started, canceled := make(chan struct{}), make(chan struct{})
	deployment := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-r.Context().Done()
		close(canceled)
	}))
	defer deployment.Close()
	h := &GuacamoleHandler{DeploymentURL: deployment.URL, ServiceTokens: NewServiceTokenClient(config.Auth), httpClient: deployment.Client(), AccessCheckInterval: time.Millisecond}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan int, 1)
	go func() {
		done <- h.revalidateConnectionAccess(ctx, 43, "user-token", time.Now(), func(string, string, ...any) {})
	}()
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("access request did not start")
	}
	cancel()
	select {
	case code := <-done:
		if code != 0 {
			t.Fatalf("cancellation treated as revocation: %d", code)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("access monitor did not stop")
	}
	select {
	case <-canceled:
	case <-time.After(2 * time.Second):
		t.Fatal("HTTP request was not canceled")
	}
}

func TestGuacamoleAccessMonitorRetriesNetworkFailures(t *testing.T) {
	config, _ := mockConnectionServices(t, connectionCredentials{})
	var calls atomic.Int32
	h := &GuacamoleHandler{DeploymentURL: "http://deployment.invalid", ServiceTokens: NewServiceTokenClient(config.Auth), AccessCheckInterval: time.Millisecond}
	h.httpClient = &http.Client{Transport: guacAccessTransport(func(r *http.Request) (*http.Response, error) {
		if calls.Add(1) == 1 {
			return nil, io.ErrUnexpectedEOF
		}
		return &http.Response{StatusCode: 403, Body: io.NopCloser(strings.NewReader("sensitive-body")), Header: make(http.Header)}, nil
	})}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	var messages []string
	code := h.revalidateConnectionAccess(ctx, 43, "user-token", time.Now(), func(event, detail string, args ...any) {
		messages = append(messages, event+" "+fmt.Sprintf(detail, args...))
	})
	if code != 403 || calls.Load() != 2 || len(messages) != 2 || !strings.Contains(messages[0], "access_check_error") || !strings.Contains(messages[1], "access_revoked") {
		t.Fatalf("code=%d calls=%d logs=%v", code, calls.Load(), messages)
	}
	assertGuacamoleLogsRedacted(t, strings.Join(messages, "\n"), "user-token", "service-token", "sensitive-body")
}

type guacAccessTransport func(*http.Request) (*http.Response, error)

func (f guacAccessTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
