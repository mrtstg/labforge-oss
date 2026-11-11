package main

import (
	"fmt"
	"log"
	"net/http"
)

func main() {
	config, err := LoadConfigFromEnv()
	if err != nil {
		log.Fatal(err)
	}
	if config.Proxmox.InsecureSkipVerify {
		log.Printf("WARNING: Proxmox TLS certificate verification is disabled")
	}

	proxmox, err := NewProxmoxClient(config.Proxmox)
	if err != nil {
		log.Fatal(err)
	}
	serviceTokens := NewServiceTokenClient(config.Auth)

	proxyConfig := ProxyConfig{
		ClusterURL:           config.ClusterURL,
		ServiceTokens:        serviceTokens,
		TokenEndpoint:        fmt.Sprintf("%s/api/deployment/vmport/access", config.DeploymentURL),
		Proxmox:              proxmox,
		ClientMaxMessageSize: config.ClientMaxMessageSize,
		InfoLog:              log.Printf,
		ErrorLog:             log.Printf,
	}

	handler := NewWebsocketVncProxyHandler(proxyConfig)
	defer handler.Close()

	server := &http.Server{
		Addr:    ":6080",
		Handler: gatewayHandler(handler, config, serviceTokens),
	}
	log.Printf("event=gateway_starting listen=%s guacamole_configured=%t", server.Addr, config.GuacdAddress != "")
	if err := server.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatal(err)
	}
}

func gatewayHandler(vnc http.Handler, config Config, serviceTokens *ServiceTokenClient) http.Handler {
	mux := http.NewServeMux()
	mux.Handle("/api/guacamole", &GuacamoleHandler{
		Address:       config.GuacdAddress,
		DeploymentURL: config.DeploymentURL,
		ServiceTokens: serviceTokens,
		Logf:          log.Printf,
		httpClient:    &http.Client{Timeout: defaultTimeout, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
	})
	mux.Handle("/", vnc)
	return mux
}
