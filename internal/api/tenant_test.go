package api

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/gobuffalo/pop/v6"
	"github.com/gofrs/uuid"
	jwt "github.com/golang-jwt/jwt/v5"
	"github.com/stretchr/testify/require"
	"github.com/supabase/auth/internal/api/apierrors"
	"github.com/supabase/auth/internal/api/apilimiter"
	"github.com/supabase/auth/internal/api/provider"
	"github.com/supabase/auth/internal/api/sms_provider"
	"github.com/supabase/auth/internal/conf"
	"github.com/supabase/auth/internal/conf/confload"
	"github.com/supabase/auth/internal/mailer/mockclient"
	"github.com/supabase/auth/internal/models"
	"github.com/supabase/auth/internal/storage"
	"github.com/supabase/auth/internal/storage/test"
)

// tenantEnv is an API with a mock mailer, one project and one organization.
type tenantEnv struct {
	t              *testing.T
	api            *API
	config         *conf.GlobalConfiguration
	mailer         *mockclient.MockMailer
	projectID      uuid.UUID
	organizationID uuid.UUID
	admin          *models.User
}

func newTenantEnv(t *testing.T, configure func(*conf.GlobalConfiguration)) *tenantEnv {
	t.Helper()
	config, err := confload.LoadGlobal(apiTestConfig)
	require.NoError(t, err)
	config.SMTP.MaxFrequency = 0
	if configure != nil {
		configure(config)
	}
	conn, err := test.SetupDBConnection(config)
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	e := &tenantEnv{t: t, config: config, mailer: &mockclient.MockMailer{}}
	e.api = NewAPIWithVersion(config, conn, apiTestVersion, WithMailer(e.mailer), WithLimiter(apilimiter.New(config)))
	e.projectID, e.organizationID, e.admin = InitializeTestDatabase(t, e.api, config)
	return e
}

// exec runs SQL as the database owner, because projects and organizations are
// not writable by the auth server.
func (e *tenantEnv) exec(query string, args ...interface{}) {
	e.t.Helper()
	u, err := url.Parse(e.config.DB.URL)
	require.NoError(e.t, err)
	u.User = url.UserPassword("postgres", "root")
	db, err := pop.NewConnection(&pop.ConnectionDetails{Dialect: "postgres", URL: u.String()})
	require.NoError(e.t, err)
	require.NoError(e.t, db.Open())
	defer db.Close()
	require.NoError(e.t, db.RawQuery(query, args...).Exec())
}

// addOrganization creates an organization with an admin, in a new project when
// projectID is nil.
func (e *tenantEnv) addOrganization(projectID uuid.UUID) (uuid.UUID, uuid.UUID) {
	e.t.Helper()
	if projectID == uuid.Nil {
		projectID = uuid.Must(uuid.NewV4())
		e.exec("INSERT INTO auth.projects (id, name) VALUES (?, ?)", projectID, "project-"+projectID.String())
	}
	organizationID := uuid.Must(uuid.NewV4())
	admin, err := models.NewUser("", "admin-"+organizationID.String()+"@example.com", "", e.config.JWT.Aud, nil, uuid.Nil, projectID)
	require.NoError(e.t, err)
	require.NoError(e.t, e.api.db.Create(admin, "organization_id", "organization_role"))
	e.exec("INSERT INTO auth.organizations (id, name, project_id, admin_id) VALUES (?, ?, ?, ?)", organizationID, "organization-"+organizationID.String(), projectID, admin.ID)
	e.exec("INSERT INTO auth.organizations_config (organization_id, project_id, tier) VALUES (?, ?, 'free')", organizationID, projectID)
	e.exec("UPDATE auth.users SET organization_id = ?, organization_role = 'admin' WHERE id = ?", organizationID, admin.ID)
	return projectID, organizationID
}

func (e *tenantEnv) addUser(email string, organizationID, projectID uuid.UUID) *models.User {
	e.t.Helper()
	user, err := models.NewUser("", email, "password", e.config.JWT.Aud, nil, organizationID, projectID)
	require.NoError(e.t, err)
	exclude := []string{"organization_role"}
	if organizationID == uuid.Nil {
		exclude = append(exclude, "organization_id")
	}
	require.NoError(e.t, e.api.db.Create(user, exclude...))
	require.NoError(e.t, user.Confirm(e.api.db))
	return user
}

func (e *tenantEnv) findUser(email string) *models.User {
	e.t.Helper()
	user, err := models.FindUserByEmailAndAudience(e.api.db, email, e.config.JWT.Aud, uuid.Nil, e.projectID)
	require.NoError(e.t, err)
	return user
}

func (e *tenantEnv) do(method, path, token string, body map[string]interface{}) *httptest.ResponseRecorder {
	e.t.Helper()
	encoded := ""
	if body != nil {
		b, err := json.Marshal(body)
		require.NoError(e.t, err)
		encoded = string(b)
	}
	req := httptest.NewRequest(method, "http://localhost"+path, strings.NewReader(encoded))
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	w := httptest.NewRecorder()
	e.api.handler.ServeHTTP(w, req)
	return w
}

func requireAPIError(t *testing.T, w *httptest.ResponseRecorder, status int, code string) {
	t.Helper()
	require.Equal(t, status, w.Code, w.Body.String())
	require.Contains(t, w.Body.String(), `"`+code+`"`)
}

// serviceToken returns an admin token that names no tenant.
func (e *tenantEnv) serviceToken() string {
	token, err := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.MapClaims{
		"role": "service_role",
		"aud":  e.config.JWT.Aud,
		"exp":  time.Now().Add(time.Hour).Unix(),
	}).SignedString([]byte(e.config.JWT.Secret))
	require.NoError(e.t, err)
	return token
}

func (e *tenantEnv) login(user *models.User) string {
	e.t.Helper()
	session, err := models.NewSession(user.ID, nil)
	require.NoError(e.t, err)
	require.NoError(e.t, e.api.db.Create(session))
	token, _, err := e.api.generateAccessToken(httptest.NewRequest(http.MethodPost, "/token", nil), e.api.db, user, &session.ID, models.PasswordGrant)
	require.NoError(e.t, err)
	return token
}

func (e *tenantEnv) invite(email string, organizationID, projectID uuid.UUID) *httptest.ResponseRecorder {
	return e.do(http.MethodPost, "/invite", e.serviceToken(), map[string]interface{}{
		"email": email, "organization_id": organizationID, "project_id": projectID,
	})
}

func TestRequestTenantIsChecked(t *testing.T) {
	e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
		c.Mailer.Autoconfirm = true
		c.External.Github.Enabled = true
	})
	_, otherOrganizationID := e.addOrganization(uuid.Nil)
	unknown := uuid.Must(uuid.NewV4())

	for name, tenant := range map[string][2]uuid.UUID{
		"unknown organization":            {unknown, uuid.Nil},
		"unknown project":                 {uuid.Nil, unknown},
		"organization of another project": {otherOrganizationID, e.projectID},
	} {
		t.Run(name, func(t *testing.T) {
			for path, body := range map[string]map[string]interface{}{
				"/signup":                    {"email": "a@example.com", "password": "password"},
				"/otp":                       {"email": "a@example.com"},
				"/magiclink":                 {"email": "a@example.com"},
				"/recover":                   {"email": "a@example.com"},
				"/resend":                    {"email": "a@example.com", "type": "signup"},
				"/verify":                    {"email": "a@example.com", "type": "signup", "token": "000000"},
				"/token?grant_type=password": {"email": "a@example.com", "password": "password"},
				"/invite":                    {"email": "a@example.com"},
			} {
				body["organization_id"], body["project_id"] = tenant[0], tenant[1]
				w := e.do(http.MethodPost, path, e.serviceToken(), body)
				require.Equal(t, http.StatusBadRequest, w.Code, "%s: %s", path, w.Body.String())
				require.Contains(t, w.Body.String(), "Invalid organization_id or project_id", path)
			}

			w := e.do(http.MethodGet, fmt.Sprintf("/authorize?provider=github&organization_id=%s&project_id=%s", tenant[0], tenant[1]), "", nil)
			require.Equal(t, http.StatusBadRequest, w.Code, w.Body.String())
		})
	}
}

func TestOrganizationAloneNamesItsProject(t *testing.T) {
	e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
		c.Mailer.Autoconfirm = true
		c.External.Github.Enabled = true
	})

	w := e.invite("invited@example.com", e.organizationID, uuid.Nil)
	require.Equal(t, http.StatusOK, w.Code, w.Body.String())
	require.Equal(t, e.organizationID, e.findUser("invited@example.com").OrganizationID.UUID)

	member := e.addUser("member@example.com", e.organizationID, e.projectID)
	w = e.do(http.MethodPost, "/token?grant_type=password", "", map[string]interface{}{
		"email": member.GetEmail(), "password": "password", "organization_id": e.organizationID,
	})
	require.Equal(t, http.StatusOK, w.Code, w.Body.String())

	w = e.do(http.MethodGet, "/authorize?provider=github&organization_id="+e.organizationID.String(), "", nil)
	require.Equal(t, http.StatusFound, w.Code, w.Body.String())
}

func TestSelfSignupCannotJoinOrganization(t *testing.T) {
	previous := sms_provider.MockProvider
	sms_provider.MockProvider = &partialConfirmSms{}
	t.Cleanup(func() { sms_provider.MockProvider = previous })

	for _, autoconfirm := range []bool{false, true} {
		t.Run(fmt.Sprintf("autoconfirm %v", autoconfirm), func(t *testing.T) {
			e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
				c.External.Phone.Enabled = true
				c.External.AnonymousUsers.Enabled = true
				c.Mailer.Autoconfirm = autoconfirm
				c.Sms.Autoconfirm = autoconfirm
			})
			member := e.addUser("member@example.com", e.organizationID, e.projectID)
			users, err := e.api.db.Q().Count(&models.User{})
			require.NoError(t, err)

			for name, request := range map[string]struct {
				path string
				body map[string]interface{}
			}{
				"email":          {"/signup", map[string]interface{}{"email": "new@example.com", "password": "password"}},
				"existing email": {"/signup", map[string]interface{}{"email": member.GetEmail(), "password": "password"}},
				"phone":          {"/signup", map[string]interface{}{"phone": "15550009876", "password": "password"}},
				"anonymous":      {"/signup", map[string]interface{}{}},
				"email otp":      {"/otp", map[string]interface{}{"email": "new@example.com"}},
				"phone otp":      {"/otp", map[string]interface{}{"phone": "15550009876"}},
				"magic link":     {"/magiclink", map[string]interface{}{"email": "new@example.com"}},
			} {
				request.body["organization_id"], request.body["project_id"] = e.organizationID, e.projectID
				w := e.do(http.MethodPost, request.path, "", request.body)
				require.Equal(t, http.StatusUnprocessableEntity, w.Code, "%s: %s", name, w.Body.String())
				require.Contains(t, w.Body.String(), "only be joined with an invite", name)
			}

			// OAuth, ID token, Web3 and SSO all create accounts here
			for _, providerType := range []string{"google", Web3Provider, "sso:" + uuid.Must(uuid.NewV4()).String()} {
				err := e.api.db.Transaction(func(tx *storage.Connection) error {
					_, _, terr := e.api.createAccountFromExternalIdentity(tx, httptest.NewRequest(http.MethodGet, "/callback", nil), &provider.UserProvidedData{
						Emails:   []provider.Email{{Email: "new@example.com", Verified: true, Primary: true}},
						Metadata: &provider.Claims{Subject: "new", Email: "new@example.com", EmailVerified: true},
					}, providerType, false, e.organizationID, e.projectID)
					return terr
				})
				var httpError *HTTPError
				require.ErrorAs(t, err, &httpError, providerType)
				require.Equal(t, apierrors.ErrorCodeSignupDisabled, httpError.ErrorCode, providerType)
			}

			after, err := e.api.db.Q().Count(&models.User{})
			require.NoError(t, err)
			require.Equal(t, users, after)

			// the project alone works, and leaves the user without an organization
			w := e.do(http.MethodPost, "/otp", "", map[string]interface{}{"email": "new@example.com", "project_id": e.projectID})
			require.Equal(t, http.StatusOK, w.Code, w.Body.String())
			require.False(t, e.findUser("new@example.com").OrganizationID.Valid)
			w = e.do(http.MethodPost, "/signup", "", map[string]interface{}{"project_id": e.projectID})
			require.Equal(t, http.StatusOK, w.Code, w.Body.String())
		})
	}
}

// An admin may have created the user in the organization already.
func TestUnconfirmedMemberSignsInWithOrganization(t *testing.T) {
	for _, autoconfirm := range []bool{false, true} {
		t.Run(fmt.Sprintf("autoconfirm %v", autoconfirm), func(t *testing.T) {
			e := newTenantEnv(t, func(c *conf.GlobalConfiguration) { c.Mailer.Autoconfirm = autoconfirm })
			member, err := models.NewUser("", "member@example.com", "", e.config.JWT.Aud, nil, e.organizationID, e.projectID)
			require.NoError(t, err)
			require.NoError(t, e.api.db.Create(member, "organization_role"))

			w := e.do(http.MethodPost, "/magiclink", "", map[string]interface{}{
				"email": member.GetEmail(), "organization_id": e.organizationID,
				"code_challenge": strings.Repeat("a", 43), "code_challenge_method": "plain",
			})
			require.Equal(t, http.StatusOK, w.Code, w.Body.String())
			found := e.findUser(member.GetEmail())
			require.Equal(t, member.ID, found.ID)
			require.Equal(t, e.organizationID, found.OrganizationID.UUID)

			flow := &models.FlowState{}
			require.NoError(t, e.api.db.Q().Where("user_id = ?", member.ID).First(flow))
			require.Equal(t, e.organizationID, flow.OrganizationID.UUID)
		})
	}
}

func TestProjectAloneIsEnoughToVerify(t *testing.T) {
	e := newTenantEnv(t, nil)
	user := e.addUser("project-only@example.com", uuid.Nil, e.projectID)

	w := e.do(http.MethodPost, "/magiclink", "", map[string]interface{}{"email": user.GetEmail(), "project_id": e.projectID})
	require.Equal(t, http.StatusOK, w.Code, w.Body.String())
	require.Len(t, e.mailer.MagicLinkMailCalls, 1)

	w = e.do(http.MethodPost, "/verify", "", map[string]interface{}{
		"type": "magiclink", "email": user.GetEmail(), "project_id": e.projectID, "token": e.mailer.MagicLinkMailCalls[0].OTP,
	})
	require.Equal(t, http.StatusOK, w.Code, w.Body.String())
}

func TestSmsOtpCreatesUserInProject(t *testing.T) {
	sms := &partialConfirmSms{}
	previous := sms_provider.MockProvider
	sms_provider.MockProvider = sms
	t.Cleanup(func() { sms_provider.MockProvider = previous })

	for _, autoconfirm := range []bool{false, true} {
		t.Run(fmt.Sprintf("autoconfirm %v", autoconfirm), func(t *testing.T) {
			e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
				c.External.Phone.Enabled = true
				c.Sms.Autoconfirm = autoconfirm
				c.Sms.MaxFrequency = 0
			})
			const phone = "15550009876"
			w := e.do(http.MethodPost, "/otp", "", map[string]interface{}{"phone": phone, "project_id": e.projectID})
			require.Equal(t, http.StatusOK, w.Code, w.Body.String())

			user, err := models.FindUserByPhoneAndAudience(e.api.db, phone, e.config.JWT.Aud, uuid.Nil, e.projectID)
			require.NoError(t, err)
			require.Equal(t, e.projectID, user.ProjectID)
			require.False(t, user.OrganizationID.Valid)
		})
	}
}

func TestOneOrganizationPerProject(t *testing.T) {
	e := newTenantEnv(t, func(c *conf.GlobalConfiguration) { c.Mailer.Autoconfirm = true })
	_, secondOrganizationID := e.addOrganization(e.projectID)
	user := e.addUser("member@example.com", e.organizationID, e.projectID)
	identity, err := models.NewIdentity(user, "google", map[string]interface{}{"sub": "google-member", "email": user.GetEmail()})
	require.NoError(t, err)
	require.NoError(t, e.api.db.Create(identity))

	t.Run("invite", func(t *testing.T) {
		requireAPIError(t, e.invite(user.GetEmail(), secondOrganizationID, e.projectID), http.StatusUnprocessableEntity, apierrors.ErrorCodeEmailExists)
	})

	t.Run("admin create", func(t *testing.T) {
		w := e.do(http.MethodPost, "/admin/users?organization_id="+secondOrganizationID.String(), e.serviceToken(), map[string]interface{}{"email": user.GetEmail()})
		requireAPIError(t, w, http.StatusUnprocessableEntity, apierrors.ErrorCodeEmailExists)
	})

	t.Run("signup", func(t *testing.T) {
		w := e.do(http.MethodPost, "/signup", "", map[string]interface{}{
			"email": user.GetEmail(), "password": "password", "project_id": e.projectID,
		})
		requireAPIError(t, w, http.StatusUnprocessableEntity, apierrors.ErrorCodeUserAlreadyExists)
	})

	external := func(subject, email string) *provider.UserProvidedData {
		return &provider.UserProvidedData{
			Emails:   []provider.Email{{Email: email, Verified: true, Primary: true}},
			Metadata: &provider.Claims{Subject: subject, Email: email, EmailVerified: true},
		}
	}
	signIn := func(data *provider.UserProvidedData, organizationID uuid.UUID) (*models.User, error) {
		var signedIn *models.User
		err := e.api.db.Transaction(func(tx *storage.Connection) error {
			var terr error
			_, signedIn, terr = e.api.createAccountFromExternalIdentity(tx, httptest.NewRequest(http.MethodGet, "/callback", nil), data, "google", false, organizationID, e.projectID)
			return terr
		})
		return signedIn, err
	}

	t.Run("external sign-in", func(t *testing.T) {
		for _, organizationID := range []uuid.UUID{e.organizationID, uuid.Nil} {
			signedIn, err := signIn(external("google-member", user.GetEmail()), organizationID)
			require.NoError(t, err)
			require.Equal(t, user.ID, signedIn.ID)
		}

		// by external account, and by an email that is linked to no external account yet
		for _, subject := range []string{"google-member", "google-new"} {
			_, err := signIn(external(subject, user.GetEmail()), secondOrganizationID)
			var httpError *HTTPError
			require.ErrorAs(t, err, &httpError)
			require.Equal(t, apierrors.ErrorCodeEmailExists, httpError.ErrorCode)
		}
	})

	t.Run("invite accepted with an external account of another user", func(t *testing.T) {
		require.Equal(t, http.StatusOK, e.invite("second@example.com", secondOrganizationID, e.projectID).Code)
		invited := e.findUser("second@example.com")
		err := e.api.db.Transaction(func(tx *storage.Connection) error {
			_, terr := e.api.processInvite(httptest.NewRequest(http.MethodGet, "/callback", nil), tx, external("google-member", "second@example.com"), invited.ConfirmationToken, "google")
			return terr
		})
		var httpError *HTTPError
		require.ErrorAs(t, err, &httpError)
		require.Equal(t, apierrors.ErrorCodeEmailExists, httpError.ErrorCode)
	})
}

// Project admins are created with their organization and then invited with the
// project alone, so that invite must keep reaching them.
func TestProjectInviteReachesUnconfirmedOrganizationUser(t *testing.T) {
	e := newTenantEnv(t, nil)
	require.False(t, e.admin.IsConfirmed())

	for range 2 {
		w := e.invite(e.admin.GetEmail(), uuid.Nil, e.projectID)
		require.Equal(t, http.StatusOK, w.Code, w.Body.String())
	}

	invited := e.findUser(e.admin.GetEmail())
	require.Equal(t, e.admin.ID, invited.ID)
	require.Equal(t, e.organizationID, invited.OrganizationID.UUID)
	require.NotNil(t, invited.InvitedAt)
}

func TestInviteTokenIsLong(t *testing.T) {
	e := newTenantEnv(t, nil)
	require.Equal(t, http.StatusOK, e.invite("invited@example.com", e.organizationID, e.projectID).Code)
	require.Len(t, e.mailer.InviteMailCalls, 1)
	require.GreaterOrEqual(t, len(e.mailer.InviteMailCalls[0].OTP), 26)

	w := e.do(http.MethodPost, "/admin/generate_link", e.serviceToken(), map[string]interface{}{
		"type": "invite", "email": "linked@example.com", "organization_id": e.organizationID,
	})
	require.Equal(t, http.StatusOK, w.Code, w.Body.String())
	var link GenerateLinkResponse
	require.NoError(t, json.Unmarshal(w.Body.Bytes(), &link))
	require.GreaterOrEqual(t, len(link.EmailOtp), 26)
	require.Equal(t, e.organizationID, e.findUser("linked@example.com").OrganizationID.UUID)

	// asking for the email again must not replace the token with a short code
	e.mailer.Reset()
	w = e.do(http.MethodPost, "/resend", "", map[string]interface{}{"type": "signup", "email": "invited@example.com", "project_id": e.projectID})
	require.Equal(t, http.StatusOK, w.Code, w.Body.String())
	require.Empty(t, e.mailer.ConfirmationMailCalls)
	require.Len(t, e.mailer.InviteMailCalls, 1)
	require.GreaterOrEqual(t, len(e.mailer.InviteMailCalls[0].OTP), 26)
}

func TestInviteNeedsProviderWhileEmailIsDisabled(t *testing.T) {
	e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
		c.External.Email.Enabled = false
		c.External.Github.Enabled = true
	})
	const email = "invited@example.com"
	require.Equal(t, http.StatusOK, e.invite(email, e.organizationID, e.projectID).Code)
	token := e.findUser(email).ConfirmationToken
	otp := e.mailer.InviteMailCalls[0].OTP

	for _, verificationType := range []string{"signup", "invite", "email"} {
		w := e.do(http.MethodGet, "/verify?type="+verificationType+"&token="+token, "", nil)
		require.NotContains(t, w.Header().Get("Location"), "access_token", verificationType)

		w = e.do(http.MethodPost, "/verify", "", map[string]interface{}{"type": verificationType, "token_hash": token})
		require.NotEqual(t, http.StatusOK, w.Code, verificationType)

		w = e.do(http.MethodPost, "/verify", "", map[string]interface{}{"type": verificationType, "email": email, "token": otp, "project_id": e.projectID})
		require.NotEqual(t, http.StatusOK, w.Code, verificationType)
	}

	// a recovery email sent before email login was turned off
	e.config.External.Email.Enabled = true
	w := e.do(http.MethodPost, "/recover", "", map[string]interface{}{"email": email, "project_id": e.projectID})
	require.Equal(t, http.StatusOK, w.Code, w.Body.String())
	e.config.External.Email.Enabled = false
	w = e.do(http.MethodGet, "/verify?type=recovery&token="+e.findUser(email).RecoveryToken, "", nil)
	require.NotContains(t, w.Header().Get("Location"), "access_token")

	require.False(t, e.findUser(email).IsConfirmed())
	w = e.do(http.MethodGet, "/authorize?provider=github&invite_token="+token, "", nil)
	require.Equal(t, http.StatusFound, w.Code, w.Body.String())
}

func TestInviteLookupIsRateLimited(t *testing.T) {
	for _, path := range []string{"/accept-invite?invite_token=unknown", "/authorize?provider=github&invite_token=unknown"} {
		t.Run(path, func(t *testing.T) {
			e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
				c.External.Github.Enabled = true
				c.RateLimitHeader = "X-Forwarded-For"
				c.RateLimitHeaderPosition = 2
				c.RateLimitVerify = 30
			})
			// Values added by the caller must not get a new limit
			limited := 0
			for i := range 60 {
				req := httptest.NewRequest(http.MethodGet, "http://localhost"+path, nil)
				req.Header.Set("X-Forwarded-For", fmt.Sprintf("10.0.0.%d, 198.51.100.7, 34.1.1.1", i))
				w := httptest.NewRecorder()
				e.api.handler.ServeHTTP(w, req)
				if w.Code == http.StatusTooManyRequests {
					limited++
				}
			}
			require.GreaterOrEqual(t, limited, 25)

			req := httptest.NewRequest(http.MethodGet, "http://localhost"+path, nil)
			req.Header.Set("X-Forwarded-For", "10.0.0.1, 198.51.100.8, 34.1.1.1")
			w := httptest.NewRecorder()
			e.api.handler.ServeHTTP(w, req)
			require.NotEqual(t, http.StatusTooManyRequests, w.Code)
		})
	}
}

func TestAdminUsersTenant(t *testing.T) {
	e := newTenantEnv(t, func(c *conf.GlobalConfiguration) { c.Experimental.CursorPaginationEnabled = true })
	otherProjectID, otherOrganizationID := e.addOrganization(uuid.Nil)
	e.addUser("first@example.com", e.organizationID, e.projectID)
	e.addUser("other@example.com", otherOrganizationID, otherProjectID)

	for _, page := range []string{"page=1", "limit=50"} {
		requireAPIError(t, e.do(http.MethodGet, "/admin/users?"+page, e.serviceToken(), nil), http.StatusBadRequest, apierrors.ErrorCodeValidationFailed)
		requireAPIError(t, e.do(http.MethodGet, "/admin/users?project_id=x&"+page, e.serviceToken(), nil), http.StatusBadRequest, apierrors.ErrorCodeValidationFailed)

		for _, tenant := range []string{"organization_id=" + e.organizationID.String(), "project_id=" + e.projectID.String()} {
			w := e.do(http.MethodGet, "/admin/users?"+tenant+"&"+page, e.serviceToken(), nil)
			require.Equal(t, http.StatusOK, w.Code, w.Body.String())
			require.Contains(t, w.Body.String(), "first@example.com")
			require.NotContains(t, w.Body.String(), "other@example.com")
		}
	}
}

func TestAdminDeleteOrganizationAdmin(t *testing.T) {
	e := newTenantEnv(t, nil)
	w := e.do(http.MethodDelete, "/admin/users/"+e.admin.ID.String(), e.serviceToken(), nil)
	requireAPIError(t, w, http.StatusUnprocessableEntity, apierrors.ErrorCodeValidationFailed)
	require.Contains(t, w.Body.String(), "admin of an organization")
}

func TestOAuthClientAdminRoutes(t *testing.T) {
	e := newTenantEnv(t, func(c *conf.GlobalConfiguration) { c.OAuthServer.Enabled = true })
	body := map[string]interface{}{"client_name": "client", "redirect_uris": []string{"https://example.com/callback"}}

	for _, method := range []string{http.MethodGet, http.MethodPost} {
		require.Equal(t, http.StatusUnauthorized, e.do(method, "/admin/oauth/clients", "", body).Code)
		require.Equal(t, http.StatusForbidden, e.do(method, "/admin/oauth/clients", e.login(e.admin), body).Code)
		require.Equal(t, http.StatusNotFound, e.do(method, "/oauth/clients", e.serviceToken(), body).Code)
	}

	w := e.do(http.MethodPost, "/admin/oauth/clients", e.serviceToken(), body)
	require.Equal(t, http.StatusCreated, w.Code, w.Body.String())
	w = e.do(http.MethodGet, "/admin/oauth/clients", e.serviceToken(), nil)
	require.Equal(t, http.StatusOK, w.Code, w.Body.String())
	require.Contains(t, w.Body.String(), "https://example.com/callback")
}

func TestHandoffSessionRefresh(t *testing.T) {
	handoffID := uuid.Must(uuid.NewV4())
	e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
		c.OAuthServer.Enabled = true
		c.OAuthServer.HandoffClientID = handoffID.String()
		c.OAuthServer.HandoffRedirectURIs = []string{"https://example.com/auth/handoff"}
	})
	require.NoError(t, e.api.oauthServer.EnsureHandoffClient(context.Background()))
	other := &models.OAuthServerClient{
		ID:               uuid.Must(uuid.NewV4()),
		RegistrationType: "dynamic",
		ClientType:       models.OAuthServerClientTypePublic,
		RedirectURIs:     "https://example.com/callback",
		GrantTypes:       "authorization_code,refresh_token",
	}
	require.NoError(t, models.CreateOAuthServerClient(e.api.db, other))
	user := e.addUser("handoff@example.com", e.organizationID, e.projectID)

	refreshToken := func(clientID uuid.UUID) string {
		var token *AccessTokenResponse
		require.NoError(t, e.api.db.Transaction(func(tx *storage.Connection) error {
			var terr error
			token, terr = e.api.issueRefreshToken(httptest.NewRequest(http.MethodPost, "/token", nil), http.Header{}, tx, user, models.OAuth, models.GrantParams{OAuthClientID: &clientID})
			return terr
		}))
		return token.RefreshToken
	}
	refresh := func(token string) *httptest.ResponseRecorder {
		return e.do(http.MethodPost, "/token?grant_type=refresh_token", "", map[string]interface{}{"refresh_token": token})
	}

	// The product frontends refresh without a client_id, again and again
	token := refreshToken(handoffID)
	for range 2 {
		w := refresh(token)
		require.Equal(t, http.StatusOK, w.Code, w.Body.String())
		var response AccessTokenResponse
		require.NoError(t, json.Unmarshal(w.Body.Bytes(), &response))
		token = response.RefreshToken
	}

	w := refresh(refreshToken(other.ID))
	require.Equal(t, http.StatusBadRequest, w.Code, w.Body.String())
	require.Contains(t, w.Body.String(), "invalid_client")

	token = refreshToken(handoffID)
	e.config.OAuthServer.HandoffClientID = ""
	w = refresh(token)
	require.Equal(t, http.StatusBadRequest, w.Code, w.Body.String())
	require.Contains(t, w.Body.String(), "invalid_client")
}

func TestLinkIdentityUsesTenantOfUser(t *testing.T) {
	e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
		c.External.Github.Enabled = true
		c.Security.ManualLinkingEnabled = true
	})
	otherProjectID, otherOrganizationID := e.addOrganization(uuid.Nil)
	user := e.addUser("linker@example.com", e.organizationID, e.projectID)
	token := e.login(user)

	for _, query := range []string{"", fmt.Sprintf("&organization_id=%s&project_id=%s", otherOrganizationID, otherProjectID)} {
		w := e.do(http.MethodGet, "/user/identities/authorize?provider=github"+query, token, nil)
		require.Equal(t, http.StatusFound, w.Code, w.Body.String())
		location, err := url.Parse(w.Header().Get("Location"))
		require.NoError(t, err)
		flow, err := models.FindFlowStateByID(e.api.db, location.Query().Get("state"))
		require.NoError(t, err)
		require.Equal(t, e.organizationID, flow.OrganizationID.UUID)
		require.Equal(t, e.projectID, flow.ProjectID)
	}
}

func TestCORSAllowsPatch(t *testing.T) {
	e := newTenantEnv(t, nil)
	for _, method := range []string{http.MethodPatch, http.MethodDelete} {
		req := httptest.NewRequest(http.MethodOptions, "http://localhost/passkeys/"+uuid.Must(uuid.NewV4()).String(), nil)
		req.Header.Set("Origin", "https://example.com")
		req.Header.Set("Access-Control-Request-Method", method)
		w := httptest.NewRecorder()
		e.api.handler.ServeHTTP(w, req)
		require.Contains(t, w.Header().Get("Access-Control-Allow-Methods"), method)
	}
}

func TestWhitelistEmailLimits(t *testing.T) {
	request := func(e *tenantEnv, email string) *httptest.ResponseRecorder {
		return e.do(http.MethodPost, "/whitelist", "", map[string]interface{}{"project_id": e.projectID, "email": email, "answers": map[string]string{}})
	}

	t.Run("allow list", func(t *testing.T) {
		e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
			c.External.Email.AuthorizedAddresses = []string{"allowed@example.com"}
		})
		requireAPIError(t, request(e, "other@example.com"), http.StatusBadRequest, apierrors.ErrorCodeEmailAddressNotAuthorized)
		require.Empty(t, e.mailer.WhitelistConfirmationMailCalls)
		require.Equal(t, http.StatusOK, request(e, "allowed@example.com").Code)
		require.Len(t, e.mailer.WhitelistConfirmationMailCalls, 1)
	})

	t.Run("email budget", func(t *testing.T) {
		e := newTenantEnv(t, func(c *conf.GlobalConfiguration) {
			c.Mailer.Autoconfirm = false
			require.NoError(t, c.RateLimitEmailSent.Decode("2"))
		})
		for i := range 2 {
			require.Equal(t, http.StatusOK, request(e, fmt.Sprintf("user%d@example.com", i)).Code)
		}
		requireAPIError(t, request(e, "user3@example.com"), http.StatusTooManyRequests, apierrors.ErrorCodeOverEmailSendRateLimit)
		require.Len(t, e.mailer.WhitelistConfirmationMailCalls, 2)
	})
}
