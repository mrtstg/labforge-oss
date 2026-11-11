package main

import (
	"net/http"
	"net/url"
	"strings"
)

// nginx preserves the public Host. Do not trust X-Forwarded-Host or Origin as
// authentication: native clients may omit Origin but still need a valid token.
func sameOrigin(r *http.Request) bool {
	origins := r.Header.Values("Origin")
	if len(origins) == 0 {
		return true
	}
	if len(origins) != 1 {
		return false
	}
	origin, err := url.Parse(origins[0])
	return err == nil && (origin.Scheme == "http" || origin.Scheme == "https") &&
		origin.User == nil && origin.Host != "" && strings.EqualFold(origin.Host, r.Host) &&
		origin.Path == "" && origin.RawQuery == "" && origin.Fragment == ""
}
