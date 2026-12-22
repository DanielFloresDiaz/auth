package templatemailer

import (
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"

	"github.com/gofrs/uuid"
	"github.com/stretchr/testify/require"
	"github.com/supabase/auth/internal/conf"
	"github.com/supabase/auth/internal/models"
)

func TestInviteAndWhitelistMailUseConfiguredTemplates(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/invite", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`custom /invite {{ .Email }} {{ .ConfirmationURL }}`))
	})
	mux.HandleFunc("/whitelist", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`custom /whitelist {{ .Email }} {{ .ConfirmationURL }}`))
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	projectID := uuid.Must(uuid.NewV4())
	user, err := models.NewUser("", "invited@example.com", "", "authenticated", nil, uuid.Nil, projectID)
	require.NoError(t, err)
	user.ConfirmationToken = "token"
	external, err := url.Parse("http://localhost:9999")
	require.NoError(t, err)
	req := httptest.NewRequest(http.MethodPost, "/invite", nil)

	send := func(cfg *conf.GlobalConfiguration) (invite, whitelist string) {
		client := &recordingMailClient{}
		mailer := New(cfg, client, NewCache())
		require.NoError(t, mailer.InviteMail(req, user, "otp", "https://example.com", external))
		invite = client.body
		require.NoError(t, mailer.WhitelistConfirmationMail(req, projectID.String(), "asks@example.com", "http://localhost:9999/whitelist/confirm?token=token"))
		return invite, client.body
	}

	cfg := &conf.GlobalConfiguration{SiteURL: "https://example.com"}
	cfg.External.Google.Enabled = true
	cfg.Mailer.TemplateMaxSize = 1000000

	invite, whitelist := send(cfg)
	require.NotContains(t, invite, "custom")
	require.NotContains(t, whitelist, "custom")
	for _, body := range []string{invite, whitelist} {
		require.NotContains(t, body, "&amp;rsquo;")
		require.NotContains(t, body, "&amp;mdash;")
	}

	cfg.Mailer.Templates.Invite = server.URL + "/invite"
	cfg.Mailer.Templates.WhitelistConfirmation = server.URL + "/whitelist"
	invite, whitelist = send(cfg)
	require.Contains(t, invite, "custom /invite invited@example.com http://localhost:9999/")
	require.Contains(t, whitelist, "custom /whitelist asks@example.com http://localhost:9999/whitelist/confirm")
}
