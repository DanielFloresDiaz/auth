package cmd

import (
	"github.com/gofrs/uuid"
	"github.com/sirupsen/logrus"
	"github.com/spf13/cobra"
	"github.com/supabase/auth/internal/conf"
	"github.com/supabase/auth/internal/models"
	"github.com/supabase/auth/internal/storage"
)

var autoconfirm, isAdmin bool
var audience string

func getAudience(c *conf.GlobalConfiguration) string {
	if audience == "" {
		return c.JWT.Aud
	}

	return audience
}

func adminCmd() *cobra.Command {
	var adminCmd = &cobra.Command{
		Use: "admin",
	}

	adminCmd.AddCommand(&adminCreateUserCmd, &adminDeleteUserCmd)
	adminCmd.PersistentFlags().StringVarP(&audience, "aud", "a", "", "Set the new user's audience")

	adminCreateUserCmd.Flags().BoolVar(&autoconfirm, "confirm", false, "Automatically confirm user without sending an email")
	adminCreateUserCmd.Flags().BoolVar(&isAdmin, "admin", false, "Create user with admin privileges")

	return adminCmd
}

var adminCreateUserCmd = cobra.Command{
	Use: "createuser <email> <password> <organization_id> <project_id> [role]",
	Run: func(cmd *cobra.Command, args []string) {
		if len(args) < 4 {
			logrus.Fatal("Not enough arguments to createuser command. Expected at least email, password, organization_id and project_id values")
			return
		}

		execWithConfigAndArgs(cmd, adminCreateUser, args)
	},
}

var adminDeleteUserCmd = cobra.Command{
	Use: "deleteuser <email or user_id> <organization_id>",
	Run: func(cmd *cobra.Command, args []string) {
		if len(args) < 2 {
			logrus.Fatal("Not enough arguments to deleteuser command. Expected at least ID or email and organization_id values")
			return
		}

		execWithConfigAndArgs(cmd, adminDeleteUser, args)
	},
}

func adminCreateUser(config *conf.GlobalConfiguration, args []string) {
	db, err := storage.Dial(config)
	if err != nil {
		logrus.Fatalf("Error opening database: %+v", err)
	}
	defer db.Close()

	aud := getAudience(config)
	organization_id := uuid.Must(uuid.FromString(args[2]))
	project_id := uuid.Must(uuid.FromString(args[3]))

	if user, err := models.IsDuplicatedEmail(db, args[0], aud, nil, config.Experimental.ProviderLinkingDomains, uuid.Nil, project_id); user != nil {
		logrus.Fatalf("Error creating new user: user already exists")
	} else if err != nil {
		logrus.Fatalf("Error checking user email: %+v", err)
	}

	user, err := models.NewUser("", args[0], args[1], aud, nil, organization_id, project_id)
	if err != nil {
		logrus.Fatalf("Error creating new user: %+v", err)
	}

	err = db.Transaction(func(tx *storage.Connection) error {
		var terr error
		if terr = tx.Create(user, "organization_role"); terr != nil {
			return terr
		}

		if len(args) > 4 {
			if terr = user.SetRole(tx, args[4]); terr != nil {
				return terr
			}
		} else if isAdmin {
			if terr = user.SetRole(tx, config.JWT.AdminGroupName); terr != nil {
				return terr
			}
		}

		if config.Mailer.Autoconfirm || autoconfirm {
			if terr = user.Confirm(tx); terr != nil {
				return terr
			}
		}
		return nil
	})
	if err != nil {
		logrus.Fatalf("Unable to create user (%s): %+v", args[0], err)
	}

	logrus.Infof("Created user: %s", args[0])
}

func adminDeleteUser(config *conf.GlobalConfiguration, args []string) {
	db, err := storage.Dial(config)
	if err != nil {
		logrus.Fatalf("Error opening database: %+v", err)
	}
	defer db.Close()

	organizationID, err := uuid.FromString(args[1])
	if err != nil {
		logrus.Fatalf("organization_id must be a UUID: %+v", err)
	}
	user, err := models.FindUserByEmailAndAudience(db, args[0], getAudience(config), organizationID, uuid.Nil)
	if models.IsNotFoundError(err) {
		userID, perr := uuid.FromString(args[0])
		if perr != nil {
			logrus.Fatalf("Error finding user (%s): %+v", args[0], err)
		}
		user, err = models.FindUserByID(db, userID)
	}
	if err != nil {
		logrus.Fatalf("Error finding user (%s): %+v", args[0], err)
	}

	if err = db.Destroy(user); err != nil {
		logrus.Fatalf("Error removing user (%s): %+v", args[0], err)
	}

	logrus.Infof("Removed user: %s", args[0])
}
