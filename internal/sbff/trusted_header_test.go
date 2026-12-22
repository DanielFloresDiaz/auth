package sbff

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/require"
	"github.com/supabase/auth/internal/conf"
)

func TestTrustedHeaderMiddleware(t *testing.T) {
	const peer = "192.0.2.1"

	for _, tc := range []struct {
		name     string
		position uint
		headers  []string
		addr     string
		found    bool
	}{
		{"disabled", 0, []string{"198.51.100.7, 34.1.1.1"}, "", false},
		{"no header", 2, nil, "", false},
		{"client and proxy", 2, []string{"198.51.100.7, 34.1.1.1"}, "198.51.100.7", true},
		{"extra values from the caller", 2, []string{"10.0.0.1, 10.0.0.2, 198.51.100.7, 34.1.1.1"}, "198.51.100.7", true},
		{"extra header lines from the caller", 2, []string{"10.0.0.1", "198.51.100.7, 34.1.1.1"}, "198.51.100.7", true},
		{"last value", 1, []string{"10.0.0.1, 198.51.100.7"}, "198.51.100.7", true},
		{"IPv6", 2, []string{"10.0.0.1, 2001:DB8::1, 34.1.1.1"}, "2001:db8::1", true},
		{"too few values", 2, []string{"10.0.0.1"}, peer, true},
		{"not an address", 2, []string{"10.0.0.1, garbage, 34.1.1.1"}, peer, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			cfg := &conf.GlobalConfiguration{RateLimitHeader: "X-Forwarded-For", RateLimitHeaderPosition: tc.position}
			req := httptest.NewRequest(http.MethodGet, "http://localhost", nil)
			req.RemoteAddr = peer + ":1234"
			for _, value := range tc.headers {
				req.Header.Add("X-Forwarded-For", value)
			}

			var addr string
			var found bool
			TrustedHeaderMiddleware(cfg)(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
				addr, found = GetIPAddress(r)
			})).ServeHTTP(httptest.NewRecorder(), req)
			require.Equal(t, tc.addr, addr)
			require.Equal(t, tc.found, found)
		})
	}
}
