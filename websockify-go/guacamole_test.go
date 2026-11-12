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
	"net/url"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/xgfone/go-websocket"
)

func TestGuacamoleTunnel(t *testing.T) {
	for _, protocol := range []string{"rdp", "vnc", "ssh"} {
		t.Run("protocol="+protocol, func(t *testing.T) {
			credentials := connectionCredentials{Protocol: protocol, Hostname: "desktop.internal", Port: 3390}
			if protocol == "rdp" {
				credentials.Domain = "LAB"
				credentials.RemoteApp = "||notepad"
				credentials.RemoteAppArgs = `"C:\Work\Заметки;😀.txt"`
				credentials.RemoteAppDir = `C:\Work`
			}
			if protocol == "vnc" {
				credentials.Username = "Лаборатория😀,;."
				credentials.Password = "пароль😀,;."
			}
			if protocol == "ssh" {
				credentials.Port = 22
				credentials.Username = "labuser"
				credentials.Password = "ssh-password"
			}
			config, credentialRequests := mockConnectionServices(t, credentials)
			expectedProtocol := protocol
			ignoreCert, resizeMethod := "", ""
			if protocol == "rdp" {
				ignoreCert, resizeMethod = "true", "display-update"
			}
			address, finished := mockGuacd(t, func(conn net.Conn) error {
				r := bufio.NewReader(conn)
				if err := expectGuac(r, "select", expectedProtocol); err != nil {
					return err
				}
				// Ask in an arbitrary order, including an unconfigured parameter.
				_, _ = io.WriteString(conn, encodeGuac("args", "VERSION_1_5_0", "domain", "password", "hostname", "username", "port", "ignore-cert", "resize-method", "remote-app", "remote-app-args", "remote-app-dir", "unknown-option"))
				for _, expected := range [][]string{
					{"size", "1600", "900", "144"}, {"audio"}, {"video"},
					{"image", "image/png", "image/jpeg"},
					{"connect", "VERSION_1_5_0", credentials.Domain, credentials.Password, "desktop.internal", credentials.Username, fmt.Sprint(credentials.Port), ignoreCert, resizeMethod, credentials.RemoteApp, credentials.RemoteAppArgs, credentials.RemoteAppDir, ""},
				} {
					if err := expectGuac(r, expected...); err != nil {
						return err
					}
				}
				// Send ready and a display instruction in one write to exercise
				// buffered data remaining after the handshake.
				_, _ = io.WriteString(conn, encodeGuac("ready", "test-session")+encodeGuac("name", "Рабочий стол 😀"))
				// Tunnel pings must not reach guacd.
				if err := expectGuac(r, "key", "65", "1"); err != nil {
					return err
				}
				_, _ = io.WriteString(conn, encodeGuac("sync", "1234"))
				if err := expectGuac(r, "size", "1920", "1080"); err != nil {
					return err
				}
				if err := expectGuac(r, "sync", "1234"); err != nil {
					return err
				}
				_, _ = io.WriteString(conn, encodeGuac("sync", "5678"))
				// Closing the browser must close the daemon connection too.
				_, err := r.ReadByte()
				if err != io.EOF {
					return fmt.Errorf("expected daemon connection to close, got %v", err)
				}
				return nil
			})
			config.GuacdAddress = address
			server := httptest.NewServer(gatewayHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				t.Error("Guacamole request reached the VNC handler")
			}), config, NewServiceTokenClient(config.Auth)))
			defer server.Close()
			ws := dialGuacamoleTestWebsocket(t, server.URL, "&width=1600&height=900&dpi=144")
			defer ws.SendClose(websocket.CloseNormalClosure, "test complete")
			ws.SetTimeout(3 * time.Second)
			reader := bufio.NewReader(&guacWebsocketReader{ws: ws})
			if err := expectGuac(reader, "", "test-session"); err != nil {
				t.Fatal(err)
			}
			if err := expectGuac(reader, "name", "Рабочий стол 😀"); err != nil {
				t.Fatal(err)
			}
			// Split an instruction across messages; combine another with a ping.
			_ = ws.SendTextMsg([]byte("0.,4.ping,4.1234;3.ke"))
			if err := expectGuac(reader, "", "ping", "1234"); err != nil {
				t.Fatal(err)
			}
			_ = ws.SendTextMsg([]byte("y,2.65,1.1;"))
			if err := expectGuac(reader, "sync", "1234"); err != nil {
				t.Fatal(err)
			}
			_ = ws.SendTextMsg([]byte(encodeGuac("size", "1920", "1080") + encodeGuac("sync", "1234")))
			if err := expectGuac(reader, "sync", "5678"); err != nil {
				t.Fatal(err)
			}
			_ = ws.SendClose(websocket.CloseNormalClosure, "test complete")
			if err := <-finished; err != nil {
				t.Fatal(err)
			}
			if credentialRequests.Load() != 1 {
				t.Fatalf("expected one initial credentials request, got %d", credentialRequests.Load())
			}
		})
	}
}

// The dependency's client discards HTTP-reader lookahead after Upgrade. Keep
// those bytes here because the tunnel is allowed to send its UUID immediately.
type guacamoleTestConn struct {
	net.Conn
	reader *bufio.Reader
}

func (c *guacamoleTestConn) Read(p []byte) (int, error) { return c.reader.Read(p) }

func dialGuacamoleTestWebsocket(t *testing.T, serverURL string, displayQuery ...string) *websocket.Websocket {
	t.Helper()
	req, err := http.NewRequest("GET", serverURL+"/api/guacamole?connectionId=43"+strings.Join(displayQuery, ""), nil)
	if err != nil {
		t.Fatal(err)
	}
	conn, err := net.DialTimeout("tcp", req.URL.Host, 3*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
	req.Header.Set("Upgrade", "websocket")
	req.Header.Set("Connection", "Upgrade")
	req.Header.Set("Sec-WebSocket-Version", "13")
	req.Header.Set("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")
	req.Header.Set("Sec-WebSocket-Protocol", "guacamole")
	req.AddCookie(&http.Cookie{Name: "token", Value: "user-token"})
	if err := req.Write(conn); err != nil {
		t.Fatal(err)
	}
	reader := bufio.NewReader(conn)
	resp, err := http.ReadResponse(reader, req)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusSwitchingProtocols || resp.Header.Get("Sec-WebSocket-Protocol") != "guacamole" {
		t.Fatalf("unexpected WebSocket handshake: %s", resp.Status)
	}
	return websocket.NewWebsocket(&guacamoleTestConn{Conn: conn, reader: reader}).SetClient()
}

func TestGuacamoleHandshakeCredentialsAndLegacyDaemon(t *testing.T) {
	params := url.Values{"username": {"student"}, "password": {"пароль😀,;."}}
	var sent strings.Builder
	reader := bufio.NewReader(strings.NewReader(encodeGuac("args", "password", "hostname", "username") + encodeGuac("ready", "legacy")))
	id, err := configureGuacamole(&sent, reader, "rdp", params, "1024", "768", "96")
	if err != nil || id != "legacy" {
		t.Fatalf("handshake: id=%q err=%v", id, err)
	}
	r := bufio.NewReader(strings.NewReader(sent.String()))
	for i := 0; i < 5; i++ {
		if _, err := readGuac(r, 4096); err != nil {
			t.Fatal(err)
		}
	}
	if err := expectGuac(r, "connect", params.Get("password"), "", "student"); err != nil {
		t.Fatal(err)
	}
}

func TestGuacamoleHTTPFailuresAndVNCRouting(t *testing.T) {
	handler := gatewayHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusTeapot)
	}), Config{}, nil)
	for _, tc := range []struct {
		method, path string
		upgrade      bool
		want         int
	}{
		{"GET", "/?token=101", false, 418},
		{"GET", "/other?token=101", false, 418},
		{"POST", "/api/guacamole?connectionId=43", true, 405},
		{"GET", "/api/guacamole?connectionId=43", false, 400},
		{"GET", "/api/guacamole", true, 400},
		{"GET", "/api/guacamole?connectionId=%zz", true, 400},
		{"GET", "/api/guacamole?connectionId=0", true, 400},
		{"GET", "/api/guacamole?connectionId=-1", true, 400},
		{"GET", "/api/guacamole?connectionId=abc", true, 400},
		{"GET", "/api/guacamole?connectionId=9999999999999999999999", true, 400},
		{"GET", "/api/guacamole?connectionId=43&connectionId=44", true, 400},
		{"GET", "/api/guacamole?connectionId=43&hostname=attacker", true, 400},
		{"GET", "/api/guacamole?connectionId=43&password=override", true, 400},
		{"GET", "/api/guacamole?hostname=desktop", true, 400},
		{"GET", "/api/guacamole?connectionId=43&width=0", true, 400},
		{"GET", "/api/guacamole?connectionId=43&height=-1", true, 400},
		{"GET", "/api/guacamole?connectionId=43&width=8193", true, 400},
		{"GET", "/api/guacamole?connectionId=43&width=abc", true, 400},
		{"GET", "/api/guacamole?connectionId=43&width=", true, 400},
		{"GET", "/api/guacamole?connectionId=43&width=100&width=200", true, 400},
		{"GET", "/api/guacamole?connectionId=43&dpi=47", true, 400},
		{"GET", "/api/guacamole?connectionId=43&dpi=385", true, 400},
		{"GET", "/api/guacamole?connectionId=43&dpi=96.5", true, 400},
		{"GET", "/api/guacamole?connectionId=43", true, 503},
		{"GET", "/api/guacamole?connectionId=43&width=8192&height=1&dpi=384", true, 503},
	} {
		t.Run(tc.method+tc.path, func(t *testing.T) {
			r := httptest.NewRequest(tc.method, tc.path, nil)
			r.AddCookie(&http.Cookie{Name: "token", Value: "user-token"})
			if tc.upgrade {
				r.Header.Set("Upgrade", "websocket")
			}
			w := httptest.NewRecorder()
			handler.ServeHTTP(w, r)
			if w.Code != tc.want {
				t.Fatalf("status %d, want %d: %s", w.Code, tc.want, w.Body.String())
			}
		})
	}
}

func TestGuacamoleRejectsDaemonHandshakeErrors(t *testing.T) {
	for _, reply := range []string{
		encodeGuac("error", "secret password", "512"),
		"9999999999.x;",
		encodeGuac("args", "hostname") + encodeGuac("disconnect"),
	} {
		address, finished := mockGuacd(t, func(conn net.Conn) error {
			if _, err := readGuac(bufio.NewReader(conn), 4096); err != nil {
				return err
			}
			_, err := io.WriteString(conn, reply)
			return err
		})
		config, _ := mockConnectionServices(t, connectionCredentials{Protocol: "rdp", Hostname: "desktop", Port: 3389})
		config.GuacdAddress = address
		w := httptest.NewRecorder()
		r := httptest.NewRequest("GET", "/api/guacamole?connectionId=43", nil)
		r.AddCookie(&http.Cookie{Name: "token", Value: "user-token"})
		r.Header.Set("Upgrade", "websocket")
		gatewayHandler(http.NotFoundHandler(), config, NewServiceTokenClient(config.Auth)).ServeHTTP(w, r)
		if w.Code != 502 || strings.Contains(w.Body.String(), "secret") {
			t.Fatalf("unexpected response: %d %s", w.Code, w.Body.String())
		}
		if err := <-finished; err != nil {
			t.Fatal(err)
		}
	}
}

func TestGuacamoleCodec(t *testing.T) {
	values := []string{"clipboard", "Привет 😀", "", ",;."}
	r := bufio.NewReader(strings.NewReader(encodeGuac(values...)))
	got, err := readGuac(r, 1024)
	if err != nil || !reflect.DeepEqual(got, values) {
		t.Fatalf("roundtrip: %q %v", got, err)
	}
	for _, wire := range []string{"x.a;", ".a;", "1.a!", "9999999999.a;", "5.a;", "1.\xff;", "0.,0.,0.,0.;"} {
		if _, err := readGuac(bufio.NewReader(strings.NewReader(wire)), 10); err == nil {
			t.Errorf("accepted invalid/oversized instruction %q", wire)
		}
	}
}

func TestGuacamoleVersionNegotiation(t *testing.T) {
	for _, tc := range []struct{ server, want string }{
		{"VERSION_1_0_0", "VERSION_1_0_0"},
		{"VERSION_1_5_0", "VERSION_1_5_0"},
		{"VERSION_1_6_0", "VERSION_1_5_0"},
		{"VERSION_1_10_0", "VERSION_1_5_0"},
		{"VERSION_2_0_0", "VERSION_1_5_0"},
	} {
		got, err := guacVersion(tc.server)
		if err != nil || got != tc.want {
			t.Errorf("%s: got %q, %v; want %q", tc.server, got, err, tc.want)
		}
	}
}

func mockGuacd(t *testing.T, session func(net.Conn) error) (string, <-chan error) {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	finished := make(chan error, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			finished <- err
			return
		}
		defer conn.Close()
		_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
		finished <- session(conn)
	}()
	return listener.Addr().String(), finished
}

func expectGuac(reader *bufio.Reader, want ...string) error {
	got, err := readGuac(reader, defaultClientMaxMessageSize)
	if err != nil {
		return err
	}
	if !reflect.DeepEqual(got, want) {
		return fmt.Errorf("got instruction %q, want %q", got, want)
	}
	return nil
}

// Real HTTP requests exercise separation of the service and end-user tokens.
func mockConnectionServices(t *testing.T, credentials connectionCredentials) (Config, *atomic.Int32) {
	t.Helper()
	auth := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" || r.URL.Path != "/api/auth" {
			t.Errorf("unexpected auth request: %s %s", r.Method, r.URL.Path)
		}
		_ = json.NewEncoder(w).Encode(authGrantResponse{AccessToken: "service-token", ExpiresIn: 300})
	}))
	t.Cleanup(auth.Close)
	requests := new(atomic.Int32)
	deployment := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer service-token" || r.Header.Get("X-USER-TOKEN") != "user-token" {
			t.Error("service/user token headers are incorrect")
		}
		if r.Method == "GET" && r.URL.Path == "/api/deployment/connections/43/access" {
			w.WriteHeader(http.StatusOK)
			return
		}
		requests.Add(1)
		if r.Method != "GET" || r.URL.Path != "/api/deployment/connections/43/credentials" {
			t.Errorf("unexpected deployment request: %s %s", r.Method, r.URL.Path)
		}
		if r.Header.Get("Authorization") != "Bearer service-token" || r.Header.Get("X-USER-TOKEN") != "user-token" {
			t.Error("service/user token headers are incorrect")
		}
		_ = json.NewEncoder(w).Encode(credentials)
	}))
	t.Cleanup(deployment.Close)
	return Config{Auth: AuthConfig{URL: auth.URL, ClientID: "websockify", ClientSecret: "secret"}, DeploymentURL: deployment.URL}, requests
}

func TestGuacamoleUserToken(t *testing.T) {
	for _, tc := range []struct{ header, cookie, want string }{
		{"", "user-token", "user-token"},
		{"Bearer header-token", "cookie-token", "header-token"},
		{"bearer header-token", "", "header-token"},
		{"Basic wrong", "cookie-token", ""},
		{"Bearer", "", ""}, {"", "", ""},
	} {
		r := httptest.NewRequest("GET", "/api/guacamole?connectionId=43", nil)
		if tc.header != "" {
			r.Header.Set("Authorization", tc.header)
		}
		if tc.cookie != "" {
			r.AddCookie(&http.Cookie{Name: "token", Value: tc.cookie})
		}
		if got := guacamoleUserToken(r); got != tc.want {
			t.Errorf("token=%q, want %q", got, tc.want)
		}
		if tc.want == "" {
			r.Header.Set("Upgrade", "websocket")
			w := httptest.NewRecorder()
			(&GuacamoleHandler{Address: "127.0.0.1:1"}).ServeHTTP(w, r)
			if w.Code != 401 {
				t.Errorf("unauthenticated request: got %d", w.Code)
			}
		}
	}
}

func TestGuacamoleCredentialsFailures(t *testing.T) {
	for _, tc := range []struct {
		status int
		body   string
		want   int
	}{
		{403, `{"error":"secret"}`, 403},
		{404, `{"error":"secret"}`, 404},
		{500, `{"error":"secret"}`, 502},
		{302, ``, 502},
		{200, `not json secret`, 502},
		{200, `{"protocol":"telnet","hostname":"desktop","port":23}`, 502},
		{200, `{"protocol":"rdp","port":3389}`, 502},
		{200, `{"protocol":"rdp","hostname":"desktop","port":0}`, 502},
		{200, `{"protocol":"rdp","hostname":"desktop","port":65536}`, 502},
		{200, `{"protocol":"rdp","hostname":"desktop","port":"3389"}`, 502},
	} {
		t.Run(fmt.Sprintf("%d/%s", tc.status, tc.body), func(t *testing.T) {
			config, _ := mockConnectionServices(t, connectionCredentials{})
			var requests atomic.Int32
			deployment := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if strings.HasSuffix(r.URL.Path, "/access") {
					w.WriteHeader(200)
					return
				}
				requests.Add(1)
				w.Header().Set("Location", "/redirect-must-not-be-followed")
				w.WriteHeader(tc.status)
				_, _ = io.WriteString(w, tc.body)
			}))
			defer deployment.Close()
			config.DeploymentURL = deployment.URL
			config.GuacdAddress = "127.0.0.1:1"
			r := httptest.NewRequest("GET", "/api/guacamole?connectionId=43", nil)
			r.Header.Set("Upgrade", "websocket")
			r.Header.Set("Authorization", "Bearer user-token")
			w := httptest.NewRecorder()
			gatewayHandler(http.NotFoundHandler(), config, NewServiceTokenClient(config.Auth)).ServeHTTP(w, r)
			if w.Code != tc.want || strings.Contains(w.Body.String(), "secret") {
				t.Fatalf("unexpected response: %d %s", w.Code, w.Body.String())
			}
			if requests.Load() != 1 {
				t.Errorf("expected one credentials request, got %d", requests.Load())
			}
		})
	}
}

func TestGuacamoleRefreshesRejectedServiceToken(t *testing.T) {
	var grants, requests atomic.Int32
	auth := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := grants.Add(1)
		_ = json.NewEncoder(w).Encode(authGrantResponse{AccessToken: fmt.Sprintf("service-%d", n), ExpiresIn: 300})
	}))
	defer auth.Close()
	deployment := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		if r.Header.Get("X-USER-TOKEN") != "user-token" {
			t.Error("missing raw user token")
		}
		if r.Header.Get("Authorization") == "Bearer service-1" {
			w.WriteHeader(401)
			return
		}
		if r.Header.Get("Authorization") != "Bearer service-2" {
			t.Error("wrong service token")
		}
		_, _ = io.WriteString(w, `{"protocol":"rdp","hostname":"desktop","port":3389}`)
	}))
	defer deployment.Close()
	handler := &GuacamoleHandler{DeploymentURL: deployment.URL, ServiceTokens: newTestServiceTokenClient(auth.URL), httpClient: deployment.Client()}
	creds, status, err := handler.connectionCredentials(context.Background(), 43, "user-token")
	if err != nil || status != 200 || creds.Username != "" || creds.Password != "" || creds.Hostname != "desktop" {
		t.Fatalf("credentials=%#v status=%d err=%v", creds, status, err)
	}
	if grants.Load() != 2 || requests.Load() != 2 {
		t.Fatalf("expected refresh: grants=%d requests=%d", grants.Load(), requests.Load())
	}
}
