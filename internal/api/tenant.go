package api

import (
	"context"
	"net/http"

	"github.com/gofrs/uuid"
	"github.com/supabase/auth/internal/api/apierrors"
	"github.com/supabase/auth/internal/models"
	"github.com/supabase/auth/internal/storage"
)

// resolveTenant checks the organization and project named by a request. It
// fills in projectID when only the organization is given, because every user
// belongs to a project. An unknown project or organization, or an organization
// of another project, is a bad request.
func resolveTenant(db *storage.Connection, organizationID, projectID *uuid.UUID) error {
	if *organizationID == uuid.Nil && *projectID == uuid.Nil {
		return apierrors.NewBadRequestError(apierrors.ErrorCodeValidationFailed, "Organization ID or Project ID is required")
	}

	if *organizationID == uuid.Nil {
		exists, err := models.ProjectExists(db, *projectID)
		if err != nil {
			return apierrors.NewInternalServerError("Database error finding project").WithInternalError(err)
		}
		if !exists {
			return apierrors.NewBadRequestError(apierrors.ErrorCodeValidationFailed, "Invalid organization_id or project_id")
		}
		return nil
	}

	organizationProjectID, err := models.FindOrganizationProjectID(db, *organizationID)
	if err != nil {
		return apierrors.NewInternalServerError("Database error finding organization").WithInternalError(err)
	}
	if organizationProjectID == uuid.Nil || (*projectID != uuid.Nil && *projectID != organizationProjectID) {
		return apierrors.NewBadRequestError(apierrors.ErrorCodeValidationFailed, "Invalid organization_id or project_id")
	}
	*projectID = organizationProjectID
	return nil
}

// requestTenant returns the tenant an admin request works on: the one in the
// token, or the organization_id and project_id query parameters when the token
// has none, as with a service_role token.
func (a *API) requestTenant(ctx context.Context, r *http.Request, db *storage.Connection) (organizationID, projectID uuid.UUID, err error) {
	if claims := getClaims(ctx); claims != nil {
		organizationID, projectID = claims.OrganizationID, claims.ProjectID
	}
	if organizationID == uuid.Nil && projectID == uuid.Nil {
		query := r.URL.Query()
		for name, target := range map[string]*uuid.UUID{"organization_id": &organizationID, "project_id": &projectID} {
			value := query.Get(name)
			if value == "" {
				continue
			}
			if *target, err = uuid.FromString(value); err != nil {
				return uuid.Nil, uuid.Nil, apierrors.NewBadRequestError(apierrors.ErrorCodeValidationFailed, "%s must be a UUID", name)
			}
		}
	}
	err = resolveTenant(db, &organizationID, &projectID)
	return organizationID, projectID, err
}

// checkSelfSignup refuses to put a person who creates their own account into an
// organization. Members join through an invite or an admin request.
func checkSelfSignup(organizationID uuid.UUID) error {
	if organizationID != uuid.Nil {
		return apierrors.NewUnprocessableEntityError(apierrors.ErrorCodeSignupDisabled, "An organization can only be joined with an invite. Sign up without organization_id")
	}
	return nil
}

// inOtherOrganization reports whether the request names an organization that
// the user is not in. An email and an external identity are unique per project,
// so such a user blocks the request instead of getting a second account.
func inOtherOrganization(user *models.User, organizationID uuid.UUID) bool {
	return organizationID != uuid.Nil && user.OrganizationID.UUID != organizationID
}
