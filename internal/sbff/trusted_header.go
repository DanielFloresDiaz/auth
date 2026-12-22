package sbff

import (
	"net"
	"net/http"
	"strings"

	"github.com/supabase/auth/internal/conf"
)

// TrustedHeaderMiddleware returns a middleware that reads the client IP from
// GOTRUE_RATE_LIMIT_HEADER at GOTRUE_RATE_LIMIT_HEADER_POSITION, counted from
// the right, and adds it to the request context. GetIPAddress then returns it,
// so rate limits, audit logs, sessions and captcha checks agree on the address.
//
// Values further to the left are written by the caller. When the header has
// too few values or no IP address at the position, the peer address is used
// instead of falling back to one of them. It does nothing when the position is
// 0, when the header is missing, or when Middleware already found an address.
func TrustedHeaderMiddleware(cfg *conf.GlobalConfiguration) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
			header, position := cfg.RateLimitHeader, cfg.RateLimitHeaderPosition
			_, found := GetIPAddress(r)
			if position == 0 || header == "" || found || r.Header.Get(header) == "" {
				next.ServeHTTP(rw, r)
				return
			}

			addr := addressFromRight(r.Header.Values(header), position)
			if addr == "" {
				addr = peerAddress(r)
			}
			next.ServeHTTP(rw, r.WithContext(ctxKeySBFF.WithValue(r.Context(), addr)))
		})
	}
}

// addressFromRight returns the IP address at position in the combined header
// lines, where 1 is the last value, or "" when there is none.
func addressFromRight(lines []string, position uint) string {
	values := strings.Split(strings.Join(lines, ","), ",")
	if position > uint(len(values)) {
		return ""
	}
	if ip := net.ParseIP(strings.TrimSpace(values[uint(len(values))-position])); ip != nil {
		return ip.String()
	}
	return ""
}

func peerAddress(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}
