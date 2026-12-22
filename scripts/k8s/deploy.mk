# Canonical copy: solomon/scripts/k8s/deploy.mk, synced to scripts/k8s/deploy.mk of every deploying repository
# by `make sync-bluegreen` and included by its Makefile (`include scripts/k8s/deploy.mk`).
# Docs: solomon/docs/blue-green-deployment.md ("Choosing where a version goes").
#
# Deploys are manual. Pick, for each released version, where it goes:
#   make deploy VERSION=v1.2.3 TARGET=dev        dev only
#   make deploy VERSION=v1.2.3 TARGET=prod       prod only (the new color stays idle)
#   make deploy VERSION=v1.2.3 TARGET=both       dev, then prod if dev succeeded (prod stays idle)
#   make deploy-switch VERSION=v1.2.3            send prod traffic to the idle color that runs v1.2.3
#   make deploy-status ENV=dev                   show the colors of an environment
#   make deploy-runs                             list the latest Deploy runs
# Add WATCH=1 to follow the run in the terminal, REF=<branch> to run the workflow file of another branch.
# These start GitHub Actions workflows through the GitHub CLI (`gh auth login` once); nothing runs locally
# against the cluster.

DEPLOY_VERSION_SH := scripts/k8s/deploy-version.sh
# Only values given on the command line (or in the environment) count: some Makefiles derive VERSION or ENV
# themselves, and a deploy must never pick a version nobody typed.
DEPLOY_ARG_VERSION = $(if $(filter command line environment environment override,$(origin VERSION)),$(VERSION))
DEPLOY_ARG_ENV = $(if $(filter command line,$(origin ENV)),$(ENV))
DEPLOY_GH_OPTS = $(if $(filter 1 true yes,$(WATCH)),--watch) $(if $(REF),--ref $(REF)) $(if $(DEPLOY_REPO),--repo $(DEPLOY_REPO))

.PHONY: deploy
deploy: ## Deploy a released version: make deploy VERSION=v1.2.3 TARGET=dev|prod|both [WATCH=1]
	@[ -n "$(DEPLOY_ARG_VERSION)" ] || { echo "usage: make deploy VERSION=v1.2.3 TARGET=dev|prod|both [WATCH=1]"; exit 2; }
	@[ -n "$(TARGET)" ] || { echo "TARGET is required: dev, prod or both"; exit 2; }
	bash $(DEPLOY_VERSION_SH) dispatch "$(DEPLOY_ARG_VERSION)" "$(TARGET)" $(DEPLOY_GH_OPTS)

.PHONY: deploy-switch
deploy-switch: ## Send traffic to the idle color running a version: make deploy-switch VERSION=v1.2.3 [ENV=prod] [WATCH=1]
	@[ -n "$(DEPLOY_ARG_VERSION)" ] || { echo "usage: make deploy-switch VERSION=v1.2.3 [ENV=prod] [WATCH=1]"; exit 2; }
	bash $(DEPLOY_VERSION_SH) switch "$(DEPLOY_ARG_VERSION)" --env "$(or $(DEPLOY_ARG_ENV),prod)" $(DEPLOY_GH_OPTS)

.PHONY: deploy-status
deploy-status: ## Show the blue/green colors of an environment: make deploy-status ENV=dev|prod [WATCH=1]
	@[ -n "$(DEPLOY_ARG_ENV)" ] || { echo "usage: make deploy-status ENV=dev|prod [WATCH=1]"; exit 2; }
	bash $(DEPLOY_VERSION_SH) status "$(DEPLOY_ARG_ENV)" $(DEPLOY_GH_OPTS)

.PHONY: deploy-runs
deploy-runs: ## List the latest Deploy workflow runs
	bash $(DEPLOY_VERSION_SH) runs $(if $(DEPLOY_REPO),--repo $(DEPLOY_REPO))
