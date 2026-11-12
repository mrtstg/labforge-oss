package main

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/xgfone/go-websocket"
)

// GuacamoleHandler creates a configured guacd session, then exposes it using
// the text WebSocket tunnel protocol expected by Guacamole.WebSocketTunnel.
type GuacamoleHandler struct {
	Address             string
	DeploymentURL       string
	ServiceTokens       *ServiceTokenClient
	AccessCheckInterval time.Duration
	AccessCheckMaxAge   time.Duration
	Logf                func(string, ...any)
	httpClient          *http.Client
	requestIDs          atomic.Uint64
}

func (h *GuacamoleHandler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	started := time.Now()
	requestID := h.requestIDs.Add(1)
	var connectionID int64
	status := http.StatusOK
	stage := "request"
	trace := func(event, detail string, args ...any) {
		if h.Logf != nil {
			prefix := fmt.Sprintf("event=guacamole_%s request_id=%d connection_id=%d ", event, requestID, connectionID)
			h.Logf(prefix+detail, args...)
		}
	}
	// Never log RequestURI, query, headers, cookies or upstream bodies.
	trace("request", "method=%q path=%q peer=%q", r.Method, r.URL.Path, r.RemoteAddr)
	defer func() {
		trace("finished", "stage=%s status=%d duration=%s", stage, status, time.Since(started))
	}()
	reject := func(code int, message string) {
		status = code
		trace("failed", "stage=%s status=%d reason=%q", stage, code, message)
		http.Error(w, message, code)
	}
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", http.MethodGet)
		reject(http.StatusMethodNotAllowed, "GET required")
		return
	}
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		reject(http.StatusBadRequest, "websocket upgrade required")
		return
	}
	if !sameOrigin(r) {
		reject(http.StatusForbidden, "request origin not allowed")
		return
	}
	query, err := url.ParseQuery(r.URL.RawQuery)
	if err != nil || len(query["connectionId"]) != 1 {
		reject(http.StatusBadRequest, "connectionId is required")
		return
	}
	for name, values := range query {
		if (name != "connectionId" && name != "width" && name != "height" && name != "dpi") || len(values) != 1 {
			reject(http.StatusBadRequest, "only connectionId, width, height and dpi are accepted")
			return
		}
	}
	connectionID, err = strconv.ParseInt(query.Get("connectionId"), 10, 64)
	if err != nil || connectionID <= 0 {
		reject(http.StatusBadRequest, "connectionId must be a positive integer")
		return
	}
	width, widthErr := guacamoleDisplayParameter(query, "width", 1024, 1, 8192)
	height, heightErr := guacamoleDisplayParameter(query, "height", 768, 1, 8192)
	dpi, dpiErr := guacamoleDisplayParameter(query, "dpi", 96, 48, 384)
	if widthErr != nil || heightErr != nil || dpiErr != nil {
		reject(http.StatusBadRequest, "width and height must be integers from 1 to 8192; dpi from 48 to 384")
		return
	}
	userToken := guacamoleUserToken(r)
	if userToken == "" {
		reject(http.StatusUnauthorized, "authentication required")
		return
	}
	if h.Address == "" {
		reject(http.StatusServiceUnavailable, "QUACD_URL is not configured")
		return
	}
	stage = "access"
	trace("access_check_start", "")
	accessStatus, err := h.checkConnectionAccess(r.Context(), connectionID, userToken)
	if err != nil {
		trace("access_check_error", "%s", guacamoleErrorDetails(err))
		code := upstreamStatus(err)
		if accessStatus >= 400 && accessStatus < 500 {
			code = accessStatus
		}
		reject(code, http.StatusText(code))
		return
	}
	stage = "credentials"
	trace("credentials_start", "")
	credentials, credentialStatus, err := h.connectionCredentials(r.Context(), connectionID, userToken)
	if err != nil {
		// Neither tokens nor upstream response bodies are exposed to the browser.
		trace("upstream_error", "stage=%s %s", stage, guacamoleErrorDetails(err))
		reject(credentialStatus, http.StatusText(credentialStatus))
		return
	}
	verifiedAt := time.Now()
	trace("credentials_ready", "protocol=%s", credentials.Protocol)
	params := url.Values{
		"hostname": {credentials.Hostname},
		"port":     {strconv.Itoa(credentials.Port)},
		"username": {credentials.Username},
		"password": {credentials.Password},
	}
	if credentials.Protocol == "rdp" {
		for name, value := range map[string]string{
			"domain":          strings.TrimSpace(credentials.Domain),
			"remote-app":      strings.TrimSpace(credentials.RemoteApp),
			"remote-app-args": credentials.RemoteAppArgs,
			"remote-app-dir":  strings.TrimSpace(credentials.RemoteAppDir),
		} {
			if strings.TrimSpace(value) != "" {
				params.Set(name, value)
			}
		}
		params.Set("ignore-cert", "true")
		params.Set("resize-method", "display-update")
	}

	stage = "guacd_connect"
	trace("guacd_connect_start", "")
	conn, err := (&net.Dialer{Timeout: defaultTimeout}).DialContext(r.Context(), "tcp", h.Address)
	if err != nil {
		trace("upstream_error", "stage=%s %s", stage, guacamoleErrorDetails(err))
		reject(http.StatusBadGateway, "cannot connect to guacd")
		return
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(defaultTimeout))
	reader := bufio.NewReader(conn)
	stage = "guacd_handshake"
	trace("guacd_handshake_start", "width=%s height=%s dpi=%s", width, height, dpi)
	id, err := configureGuacamole(conn, reader, credentials.Protocol, params, width, height, dpi)
	if err != nil {
		// guacd errors can contain target credentials. Do not echo or log them.
		trace("upstream_error", "stage=%s %s", stage, guacamoleErrorDetails(err))
		reject(http.StatusBadGateway, "guacd handshake failed")
		return
	}
	_ = conn.SetDeadline(time.Time{})
	trace("guacd_ready", "")

	stage = "websocket_upgrade"
	upgradeResponse := &guacamoleUpgradeResponse{ResponseWriter: w}
	ws, err := (websocket.Upgrader{
		Subprotocols: []string{"guacamole"},
		CheckOrigin:  sameOrigin,
		MaxMsgSize:   defaultClientMaxMessageSize,
		Timeout:      30 * time.Second,
	}).Upgrade(upgradeResponse, r, nil)
	if err != nil {
		// Upgrader has already sent the HTTP error. Its error messages contain
		// fixed validation reasons (or a hijack error), not request headers.
		status = upgradeResponse.status
		if status == 0 {
			status = http.StatusInternalServerError
		}
		trace("failed", "stage=%s status=%d reason=%q", stage, status, err.Error())
		return
	}
	status = http.StatusSwitchingProtocols
	stage = "relay"
	trace("connected", "status=101 setup_duration=%s", time.Since(started))
	var writes sync.Mutex
	send := func(instruction []string) error {
		writes.Lock()
		defer writes.Unlock()
		return ws.SendTextMsg([]byte(encodeGuac(instruction...)))
	}
	ws.SetPingHander(func(ws *websocket.Websocket, data []byte) {
		writes.Lock()
		defer writes.Unlock()
		_ = ws.SendPong(data)
	})
	defer func() {
		writes.Lock()
		defer writes.Unlock()
		_ = ws.SendClose(websocket.CloseNormalClosure, "0")
	}()
	// The first tunnel instruction supplies the UUID consumed by WebSocketTunnel.
	if err := send([]string{"", id}); err != nil {
		trace("closed", "leg=client %s", guacamoleErrorDetails(err))
		return
	}
	accessCtx, cancelAccess := context.WithCancel(r.Context())
	defer cancelAccess()
	accessDone := make(chan struct{})
	accessRevoked := make(chan int, 1)
	go func() {
		defer close(accessDone)
		if code := h.revalidateConnectionAccess(accessCtx, connectionID, userToken, verifiedAt, trace); code != 0 {
			accessRevoked <- code
		}
	}()

	done := make(chan struct{})
	var clientErr, upstreamErr error
	go func() {
		defer close(done)
		client := bufio.NewReader(&guacWebsocketReader{ws: ws})
		for {
			instruction, err := readGuac(client, defaultClientMaxMessageSize)
			if err != nil {
				clientErr = err
				return
			}
			if instruction[0] == "" {
				// Stability pings are tunnel-local, not guacd instructions.
				if len(instruction) >= 3 && instruction[1] == "ping" {
					err = send(instruction[:3])
				}
			} else {
				_ = conn.SetWriteDeadline(time.Now().Add(defaultTimeout))
				_, err = io.WriteString(conn, encodeGuac(instruction...))
			}
			if err != nil {
				clientErr = err
				return
			}
		}
	}()
	upstreamDone := make(chan struct{})
	go func() {
		defer close(upstreamDone)
		for {
			instruction, err := readGuac(reader, defaultProxmoxMaxMessageSize)
			if err != nil {
				upstreamErr = err
				return
			}
			if err := send(instruction); err != nil {
				upstreamErr = err
				return
			}
		}
	}()
	closeCode, closeReason := websocket.CloseNormalClosure, "0"
	accessMessage := "Доступ к подключению отозван."
	select {
	case <-done:
		trace("closed", "leg=client %s", guacamoleErrorDetails(clientErr))
	case <-upstreamDone:
		trace("closed", "leg=guacd %s", guacamoleErrorDetails(upstreamErr))
	case code := <-accessRevoked:
		trace("closed", "leg=authorization status=%d", code)
		closeCode, closeReason = websocket.ClosePolicyViolation, "771"
		if code >= 500 {
			closeReason = "519"
			accessMessage = "Не удалось подтвердить доступ к подключению. Попробуйте подключиться повторно."
		}
	}
	// Close both legs to unblock the other reader/writer before leaving.
	cancelAccess()
	_ = conn.Close()
	if closeCode == websocket.ClosePolicyViolation {
		_ = send([]string{"error", accessMessage, closeReason})
	}
	writes.Lock()
	_ = ws.SendClose(closeCode, closeReason)
	writes.Unlock()
	<-done
	<-upstreamDone
	<-accessDone
}

func (h *GuacamoleHandler) revalidateConnectionAccess(ctx context.Context, id int64, userToken string, verifiedAt time.Time, trace func(string, string, ...any)) int {
	code := monitorAccess(ctx.Done(), h.AccessCheckInterval, h.AccessCheckMaxAge, verifiedAt,
		func(checkCtx context.Context) (int, error) { return h.checkConnectionAccess(checkCtx, id, userToken) },
		func(err error) { trace("access_check_error", "%s", guacamoleErrorDetails(err)) })
	if code >= 500 {
		trace("access_check_expired", "status=%d", code)
	} else if code != 0 {
		trace("access_revoked", "status=%d", code)
	}
	return code
}

// Preserve hijacking while recording HTTP errors emitted by the WebSocket library.
type guacamoleUpgradeResponse struct {
	http.ResponseWriter
	status int
}

func (w *guacamoleUpgradeResponse) WriteHeader(status int) {
	w.status = status
	w.ResponseWriter.WriteHeader(status)
}

func (w *guacamoleUpgradeResponse) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	hijacker, ok := w.ResponseWriter.(http.Hijacker)
	if !ok {
		return nil, nil, fmt.Errorf("response writer does not support hijacking")
	}
	return hijacker.Hijack()
}

func guacamoleDisplayParameter(query url.Values, name string, fallback, min, max int) (string, error) {
	if !query.Has(name) {
		return strconv.Itoa(fallback), nil
	}
	value, err := strconv.Atoi(query.Get(name))
	if err != nil || value < min || value > max {
		return "", fmt.Errorf("invalid display parameter")
	}
	return strconv.Itoa(value), nil
}

func guacamoleUserToken(r *http.Request) string {
	if header := r.Header.Get("Authorization"); header != "" {
		parts := strings.Fields(header)
		if len(parts) == 2 && strings.EqualFold(parts[0], "Bearer") {
			return parts[1]
		}
		return ""
	}
	if cookie, err := r.Cookie("token"); err == nil {
		return cookie.Value
	}
	return ""
}

type connectionCredentials struct {
	Protocol      string `json:"protocol"`
	Hostname      string `json:"hostname"`
	Port          int    `json:"port"`
	Username      string `json:"username"`
	Password      string `json:"password"`
	Domain        string `json:"domain"`
	RemoteApp     string `json:"remoteApp"`
	RemoteAppArgs string `json:"remoteAppArgs"`
	RemoteAppDir  string `json:"remoteAppDir"`
}

// Both endpoints use the gateway's cached service token and the original
// end-user token. A rejected service token is refreshed once before retrying.
func (h *GuacamoleHandler) deploymentConnectionRequest(ctx context.Context, id int64, userToken, action string) (*http.Response, error) {
	for attempt := 0; attempt < 2; attempt++ {
		token, err := h.ServiceTokens.Token(ctx)
		if err != nil {
			return nil, err
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, fmt.Sprintf("%s/api/deployment/connections/%d/%s", h.DeploymentURL, id, action), nil)
		if err != nil {
			return nil, err
		}
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("X-USER-TOKEN", userToken)
		resp, err := h.httpClient.Do(req)
		if err != nil {
			return nil, newServiceError("deployment-api", 0, err)
		}
		if resp.StatusCode == http.StatusUnauthorized && attempt == 0 {
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, maxServiceResponseSize))
			resp.Body.Close()
			h.ServiceTokens.Invalidate(token)
			continue
		}
		return resp, nil
	}
	return nil, fmt.Errorf("deployment-api authentication failed")
}

func (h *GuacamoleHandler) checkConnectionAccess(ctx context.Context, id int64, userToken string) (int, error) {
	resp, err := h.deploymentConnectionRequest(ctx, id, userToken, "access")
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, maxServiceResponseSize))
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return resp.StatusCode, &serviceError{service: "deployment-api", status: resp.StatusCode}
	}
	return resp.StatusCode, nil
}

func (h *GuacamoleHandler) connectionCredentials(ctx context.Context, id int64, userToken string) (connectionCredentials, int, error) {
	var credentials connectionCredentials
	resp, err := h.deploymentConnectionRequest(ctx, id, userToken, "credentials")
	if err != nil {
		return credentials, upstreamStatus(err), err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, maxServiceResponseSize))
		status := http.StatusBadGateway
		if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusNotFound {
			status = resp.StatusCode
		}
		return credentials, status, &serviceError{service: "deployment-api", status: resp.StatusCode}
	}
	err = decodeServiceJSON(resp.Body, &credentials)
	if err != nil || (credentials.Protocol != "rdp" && credentials.Protocol != "vnc" && credentials.Protocol != "ssh") || strings.TrimSpace(credentials.Hostname) == "" || credentials.Port < 1 || credentials.Port > 65535 {
		return connectionCredentials{}, http.StatusBadGateway, fmt.Errorf("invalid deployment-api credentials response")
	}
	return credentials, http.StatusOK, nil
}

// Log only structured metadata. Arbitrary error strings can contain URLs,
// credentials, server-supplied text or clipboard/session contents.
func guacamoleErrorDetails(err error) string {
	var serviceErr *serviceError
	if errors.As(err, &serviceErr) {
		return fmt.Sprintf("service=%s upstream_status=%d timeout=%t", serviceErr.service, serviceErr.status, serviceErr.timeout)
	}
	var handshakeErr *guacdHandshakeError
	if errors.As(err, &handshakeErr) {
		return fmt.Sprintf("handshake_phase=%s guacd_status=%d", handshakeErr.phase, handshakeErr.status)
	}
	if errors.Is(err, context.Canceled) {
		return "reason=canceled"
	}
	if errors.Is(err, io.EOF) {
		return "reason=eof"
	}
	if errors.Is(err, net.ErrClosed) {
		return "reason=closed"
	}
	if errors.Is(err, syscall.ECONNREFUSED) {
		return "reason=connection_refused"
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		return "reason=timeout"
	}
	var dnsErr *net.DNSError
	if errors.As(err, &dnsErr) {
		return "reason=dns_lookup_failed"
	}
	return fmt.Sprintf("error_type=%T", err)
}

type guacdHandshakeError struct {
	phase  string
	status int
}

func (e *guacdHandshakeError) Error() string {
	return fmt.Sprintf("guacd handshake failed waiting for %s (status %d)", e.phase, e.status)
}

func expectGuacd(reader *bufio.Reader, opcode string) ([]string, error) {
	instruction, err := readGuac(reader, defaultClientMaxMessageSize)
	if err != nil {
		return nil, err
	}
	if instruction[0] != opcode {
		code := 0
		if instruction[0] == "error" && len(instruction) > 2 {
			code, _ = strconv.Atoi(instruction[2])
		}
		return nil, &guacdHandshakeError{phase: opcode, status: code}
	}
	return instruction, nil
}

func configureGuacamole(conn io.Writer, reader *bufio.Reader, protocol string, params url.Values, width, height, dpi string) (string, error) {
	send := func(args ...string) error {
		_, err := io.WriteString(conn, encodeGuac(args...))
		return err
	}
	if err := send("select", protocol); err != nil {
		return "", err
	}
	args, err := expectGuacd(reader, "args")
	if err != nil {
		return "", err
	}
	if len(args) < 2 {
		return "", &guacdHandshakeError{phase: "args"}
	}
	values := []string{"connect"}
	for i, name := range args[1:] {
		value := params.Get(name)
		if i == 0 && strings.HasPrefix(name, "VERSION_") {
			// Negotiate at most protocol 1.5.0, also supported by the 1.6 JS client.
			var err error
			value, err = guacVersion(name)
			if err != nil {
				return "", err
			}
		}
		values = append(values, value)
	}
	images := params["image"]
	if len(images) == 0 {
		images = []string{"image/png", "image/jpeg"}
	}
	for _, instruction := range [][]string{
		{"size", width, height, dpi},
		append([]string{"audio"}, params["audio"]...),
		append([]string{"video"}, params["video"]...),
		append([]string{"image"}, images...),
		values,
	} {
		if err := send(instruction...); err != nil {
			return "", err
		}
	}
	ready, err := expectGuacd(reader, "ready")
	if err != nil {
		return "", err
	}
	if len(ready) != 2 || ready[1] == "" {
		return "", &guacdHandshakeError{phase: "ready"}
	}
	return ready[1], nil
}

func guacVersion(server string) (string, error) {
	parts := strings.Split(strings.TrimPrefix(server, "VERSION_"), "_")
	if len(parts) != 3 {
		return "", fmt.Errorf("invalid guacd protocol version")
	}
	var version [3]int
	for i, part := range parts {
		n, err := strconv.Atoi(part)
		if err != nil || n < 0 {
			return "", fmt.Errorf("invalid guacd protocol version")
		}
		version[i] = n
	}
	for i, maximum := range [3]int{1, 5, 0} {
		if version[i] < maximum {
			return server, nil
		}
		if version[i] > maximum {
			return "VERSION_1_5_0", nil
		}
	}
	return server, nil
}

// Guacamole lengths count Unicode code points, not UTF-8 bytes. Delimiters
// inside a value are data; only the length determines where the value ends.
func encodeGuac(elements ...string) string {
	var result strings.Builder
	for i, element := range elements {
		if i != 0 {
			result.WriteByte(',')
		}
		result.WriteString(strconv.Itoa(utf8.RuneCountInString(element)))
		result.WriteByte('.')
		result.WriteString(element)
	}
	result.WriteByte(';')
	return result.String()
}

func readGuac(reader *bufio.Reader, limit int) ([]string, error) {
	var elements []string
	total := 0
	for len(elements) < 4096 {
		length, digits := 0, 0
		for {
			b, err := reader.ReadByte()
			if err != nil {
				return nil, err
			}
			total++
			if b == '.' && digits > 0 {
				break
			}
			if b < '0' || b > '9' || digits >= 9 {
				return nil, fmt.Errorf("invalid Guacamole length")
			}
			digits++
			length = length*10 + int(b-'0')
		}
		if length > limit-total {
			return nil, fmt.Errorf("Guacamole instruction too large")
		}
		var value strings.Builder
		for i := 0; i < length; i++ {
			r, size, err := reader.ReadRune()
			if err != nil {
				return nil, err
			}
			if r == utf8.RuneError && size == 1 {
				return nil, fmt.Errorf("invalid Guacamole UTF-8")
			}
			total += size
			if total > limit {
				return nil, fmt.Errorf("Guacamole instruction too large")
			}
			value.WriteRune(r)
		}
		elements = append(elements, value.String())
		separator, err := reader.ReadByte()
		if err != nil {
			return nil, err
		}
		total++
		if total > limit {
			return nil, fmt.Errorf("Guacamole instruction too large")
		}
		if separator == ';' {
			return elements, nil
		}
		if separator != ',' {
			return nil, fmt.Errorf("invalid Guacamole separator")
		}
	}
	return nil, fmt.Errorf("too many Guacamole elements")
}

// Treat text WebSocket messages as a stream: instructions may be combined or
// split across messages, and RecvMsg buffers must be copied before the next call.
type guacWebsocketReader struct {
	ws      *websocket.Websocket
	pending bytes.Buffer
}

func (r *guacWebsocketReader) Read(p []byte) (int, error) {
	for r.pending.Len() == 0 {
		messages, err := r.ws.RecvMsg()
		if err != nil {
			return 0, err
		}
		for _, message := range messages {
			if message.Type != websocket.MsgTypeText {
				return 0, fmt.Errorf("Guacamole requires text WebSocket messages")
			}
			r.pending.Write(message.Data)
		}
	}
	return r.pending.Read(p)
}
