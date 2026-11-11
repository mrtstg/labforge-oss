package main

import (
	"bufio"
	"encoding/hex"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/xgfone/go-websocket"
)

func TestVNCChallengeResponse(t *testing.T) {
	response, err := vncChallengeResponse([]byte("0123456789abcdef"), "password-longer-than-eight-bytes")
	if err != nil {
		t.Fatal(err)
	}
	// Fixed vector also verifies the VNC-specific bit reversal and that only the
	// first eight password bytes contribute to the DES key.
	if got := hex.EncodeToString(response); got != "5645abeb5f1e6475e8feb11beb66ea19" {
		t.Fatalf("unexpected challenge response: %s", got)
	}

	truncated, err := vncChallengeResponse([]byte("0123456789abcdef"), "password")
	if err != nil {
		t.Fatal(err)
	}
	if string(response) != string(truncated) {
		t.Fatal("VNC password was not truncated to eight bytes")
	}
}

func TestVNCChallengeResponseRejectsInvalidChallenge(t *testing.T) {
	if _, err := vncChallengeResponse(make([]byte, 15), "password"); err == nil {
		t.Fatal("expected invalid challenge length to be rejected")
	}
}

func TestNegotiateBrowserRFBOffersNoAuthentication(t *testing.T) {
	pendingResult := make(chan []byte, 1)
	errorResult := make(chan error, 1)
	clientDone := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ws, err := (websocket.Upgrader{Subprotocols: []string{"binary"}}).Upgrade(w, r, nil)
		if err != nil {
			errorResult <- err
			return
		}
		ws.SetTimeout(time.Second)
		defer ws.SendClose(websocket.CloseNormalClosure, "test complete")
		pending, err := negotiateBrowserRFB(ws)
		if err != nil {
			errorResult <- err
			return
		}
		pendingResult <- pending
		<-clientDone
	}))
	defer server.Close()
	defer close(clientDone)

	// Preserve bytes read past HTTP 101: the server can send its RFB version
	// in the same read as the upgrade response. NewClientWebsocket drops them.
	req, err := http.NewRequest(http.MethodGet, server.URL, nil)
	if err != nil {
		t.Fatal(err)
	}
	conn, err := net.DialTimeout("tcp", req.URL.Host, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
	req.Header.Set("Upgrade", "websocket")
	req.Header.Set("Connection", "Upgrade")
	req.Header.Set("Sec-WebSocket-Version", "13")
	req.Header.Set("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")
	req.Header.Set("Sec-WebSocket-Protocol", "binary")
	if err := req.Write(conn); err != nil {
		t.Fatal(err)
	}
	reader := bufio.NewReader(conn)
	response, err := http.ReadResponse(reader, req)
	if err != nil {
		t.Fatal(err)
	}
	if response.StatusCode != http.StatusSwitchingProtocols {
		t.Fatalf("unexpected upgrade status: %s", response.Status)
	}
	client := websocket.NewWebsocket(&guacamoleTestConn{Conn: conn, reader: reader}).SetClient().SetTimeout(time.Second)
	defer client.SendClose(websocket.CloseNormalClosure, "test complete")

	if got := receiveBinaryMessage(t, client); string(got) != rfbVersion38 {
		t.Fatalf("unexpected server RFB version: %q", got)
	}
	if err := client.SendBinaryMsg([]byte(rfbVersion38)); err != nil {
		t.Fatal(err)
	}
	if got := receiveBinaryMessage(t, client); string(got) != string([]byte{1, rfbSecurityNone}) {
		t.Fatalf("unexpected security offer: %v", got)
	}
	// Coalesce the security selection and ClientInit byte to verify that bytes
	// following the gateway-owned handshake are retained for normal proxying.
	if err := client.SendBinaryMsg([]byte{rfbSecurityNone, 1}); err != nil {
		t.Fatal(err)
	}
	if got := receiveBinaryMessage(t, client); string(got) != string([]byte{0, 0, 0, 0}) {
		t.Fatalf("unexpected security result: %v", got)
	}

	select {
	case err := <-errorResult:
		t.Fatal(err)
	case pending := <-pendingResult:
		if string(pending) != string([]byte{1}) {
			t.Fatalf("unexpected retained payload: %v", pending)
		}
	case <-time.After(time.Second):
		t.Fatal("browser negotiation did not complete")
	}
}
