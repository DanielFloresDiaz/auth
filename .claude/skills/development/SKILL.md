---
name: development
description: >-
  How to develop the auth Go server (supabase/auth fork): layout, config, the
  two migration systems (Go migrations and Solomon Liquibase changelogs),
  openapi.yaml and the generated admin client, the dev/test Postgres, git hooks,
  and which checks to run. Use when changing handlers, auth flows, config,
  models, migrations, or the admin API in auth. Also covers validating every
  change (lint, typecheck, tests) and the user's project rules for this repo.
license: MIT
---

# Auth development guide

## Layout

| Path | Role |
|---|---|
| `main.go`, `cmd/` | CLI: `serve`, `migrate`, `admin`, `version` |
| `internal/api/` | HTTP handlers (signup, token, verify, OTP, OAuth, SAML, MFA, passkeys, admin, SCIM) |
| `internal/conf/` | Configuration parsed from env (`GOTRUE_*` etc.) |
| `internal/models/`, `storage/` | DB models and access |
| `internal/tokens/`, `security/`, `ratelimit/`, `hooks/`, `mailer/`, `observability/` | Cross-cutting services |
| `migrations/` | Upstream-style Go migrations (`*.up.sql`, applied by `make migrate_dev` / `hack/migrate.sh`) |
| `liquibase_migrations/` | Solomon-specific schema, roles, RLS, grants, procedures (Liquibase) |
| `openapi.yaml` | API spec. Source for `client/admin` |
| `client/admin/` | **Generated** Go admin client (`go generate ./client/admin`, oapi-codegen) |
| `docs/` | Swagger annotation files and operator docs |
| `hack/` | Scripts (migrate, Go version check, coverage, init SQL) |
| `k8s/`, `kustomize/`, `dockerfiles/` | Deployment (blue/green, see "Deployment" below) |

## Setup

```bash
make deps
make hooks                   # lefthook: gofmt check + lint on commit (needs lefthook installed)
cp example.env .env                 # host-side tools and tests
cp example.docker.env .env.docker   # read by the compose `auth` service (`auth -c=.env.docker`)
make dev                     # docker compose dev stack: Postgres :5437, init_users, Liquibase bootstrap, auth-migrate, Liquibase, auth :9999
```

`make dev` already runs the whole migration chain. Use `make dev-db` to run only that chain, and `make migrate_dev` (`hack/migrate.sh`) for the Go migrations against a running Postgres.

The Go version is pinned in `go.mod` and must match the Dockerfiles. `make check-go-version` verifies this. Change all of them together.

## Changing the API

1. Implement the handler in `internal/api/` and add its config to `internal/conf/` if needed.
2. Document it in `openapi.yaml`, update `docs/*.go` and the README Endpoints section.
3. Regenerate the admin client: `go generate ./client/admin`.
4. Add tests next to the handler. They need Postgres (`make docker-test`, or `make dev` + `make migrate_test` + `make test`).

A handler that takes `organization_id` / `project_id` calls `resolveTenant` (`internal/api/tenant.go`), which rejects unknown or mismatched IDs and fills in the project. Admin handlers use `requestTenant` (token first, then query). Emails, phones and external identities are unique per **project**: look for duplicates with `uuid.Nil` as the organization plus the project, then refuse the user with `inOtherOrganization`. Lookups for a login keep the organization filter. A public path that creates a user calls `checkSelfSignup` before it does so (see Project rules).

A secret that is looked up on its own (invite and whitelist links) uses `crypto/rand.Text()`. `crypto.GenerateOtp` codes are short and only safe together with the email or phone they were sent to.

Read the client IP with `utilities.GetIPAddress`, never from a header: it applies `GOTRUE_RATE_LIMIT_HEADER_POSITION` (`internal/sbff/trusted_header.go`).

## Migrations

- Login users + passwords are created **outside** Liquibase (`hack/init_users.sql` locally/CI; `solomon/.gcloud/init_cloud_sql_users.sh` on Cloud SQL). All non-login roles, `auth` schema, `pgcrypto`, grants, `BYPASSRLS`, and DB-scoped `search_path`s live in `liquibase_migrations/` via `changelog-master.yaml` (Liquibase **5.0.4**, `--liquibase-schema-name=public`).
- Two-phase bootstrap order (local Compose, CI, and CD GKE Job): `init_users` -> `liquibase --liquibase-schema-name=public update --changelog-file=changelog-master.yaml --context-filter=bootstrap` (`changelog-init.sql`) -> GoTrue `auth migrate` -> full Liquibase `changelog-master.yaml`.
- Changes to the upstream auth schema go in `migrations/` as a new timestamped file. Never edit an applied migration.
- Solomon tables, roles, RLS, grants, and procedures go in `liquibase_migrations/` as Liquibase changesets with `--rollback` and `logicalFilePath:<filename>`. Until something is deployed, edit the original changeset instead of adding one (see Project rules), then recreate the DBs (`make down`, `make dev`): the changed checksums fail validation on an existing volume.
- In a rollback, drop triggers before the function they use. Liquibase splits plain rollback text at every `;`, so put a rollback that creates a function inside `<sql splitStatements="false">`.
- Money columns (spend, limits, credits, `commission`) are `numeric`, in every copy of the schema. request-scheduler-rs reads them as `::float8`, so a type change must ship together with the scheduler.
- `BYPASSRLS` is a cluster-wide role attribute, and in prod the auth and product DBs share one Cloud SQL instance, so a login user's `BYPASSRLS` must be the same here as in its product's `changelog-roles.sql`. Today `solomon_admin` and `zion_admin` have it. `zion_admin` needs it because request-scheduler-rs reads `auth.organizations` (commission) and `auth.api_key_replacements` across organizations. Without it, RLS hides those rows and the scheduler silently prices spend with no commission.
- PRs touching migrations run `.github/workflows/db-diff.yaml` (gated by `vars.RUN_DB_DIFF == 'true'`, running as `liquibase_ro` via GKE Job). CD (`.github/workflows/deploy.yaml`) runs migrations before each blue/green deploy (`deploy-dev` -> `deploy-prod`, started by hand per version).
- **Migrations must be backward compatible (expand/contract).** They run while the old color still serves traffic, and a rollback sends traffic back to the old code on the new schema. Ship a destructive change (drop/rename a column or table, tighten a constraint) as a separate later release, once no running color needs the old shape.

## Merging upstream releases

- Fetch the release by commit: `git fetch --no-tags upstream <sha>`. The Makefile takes `VERSION` from `git describe`, so importing upstream's `v2.x` tags would change this fork's version.
- Upstream tracks its own `CLAUDE.md`. Ours is git-ignored, so `git merge` overwrites it silently. Back it up first, then `git rm --cached CLAUDE.md` and restore it.
- Leave out upstream's governance files (`AGENTS.md`, `AI_POLICY.md`, `SECURITY.md`, `DEVELOPMENT.md`, `.github/PULL_REQUEST_TEMPLATE.md`). They describe Supabase's own process. `CONTRIBUTING.md` here is the setup guide.
- Code that compiles can still skip tenant scoping. After a merge, check new user, identity, and flow-state queries for `organization_id`/`project_id`, and pass the tenant in new upstream tests (`InitializeTestDatabase`).
- `requireAuthentication` rejects OAuth client tokens. The configured handoff client is exempt only on `POST /logout` and the two `/oauth/authorizations` routes (`requireAuthenticationAllowHandoffClient`). Keep that exemption when upstream changes those routes.

## Deployment (blue/green)

- `deploy.yaml`: migrations → `scripts/k8s/bluegreen.sh` prepare → deploy idle color → smoke (`/health` on every pod) → switch `auth-service-<env>` → verify (switches back on failure) → `apply-shared` (Ingress) → retire the old color after `BG_RETIRE_AFTER_MINUTES`. It only runs when started for one version and target (`make deploy VERSION=v<version> TARGET=dev|prod|both`, the Deploy workflow, or a `Deploy:` line in the release tag). Prod stops after the smoke test; `make deploy-switch VERSION=v<version>` (ops `switch`) runs the switch onward. `bluegreen-ops.yaml` runs status, switch, rollback, or retire by hand.
- `kustomize/base` + `overlays/<env>`: the Deployment and its ConfigMap only. `kustomize/colors/<env>-<color>/`: `nameSuffix` + `color` label (+ dev VPA with a hard-coded `targetRef`). `kustomize/shared/`: the Ingress (`dev-auth-ingress`; names must never change). `kustomize/bluegreen/<env>.env`: script settings.
- `k8s/services/service-<env>.yaml` selects `color: ${BG_ACTIVE_COLOR}`. Never `kubectl apply` it or the overlays directly.
- `scripts/k8s/bluegreen.sh`, `.github/actions/gke-setup/`, and `.github/workflows/bluegreen-ops.yaml` are synced from solomon (`make sync-bluegreen`). Change them there; run `make check-bluegreen-layout` in solomon after editing `kustomize/` or `k8s/services/`.
- Prod needs the global static IP `auth-prod-ip`, with solomonauth.com pointing at it, before its first release. Keep `BG_VERIFY_URLS` empty in `kustomize/bluegreen/prod.env` for that release: verify runs before `apply-shared` creates the Ingress.
- Dev mounts the secret class `auth-secrets` and prod `auth-secrets-prod` (`k8s/app-secrets.yaml`), because a GitHub OAuth app has one callback URL. Every secret listed there must exist in Secret Manager, or the pods do not start.
- A key in the kustomize ConfigMap reaches the container only if `kustomize/base/deployment.yaml` references it.
- `liquibase_migrations/` is one of three copies of the Solomon auth changelogs. The others are `solomon/migrations/` (Solomon's test stack) and `zion/migrations/changelog-auth.sql` (Zion's minimal test copy). Keep all three in step when a Solomon auth table changes. `brawler/migrations/changelog-auth.sql` and the Rust services (the rate-limiter-rs and request-scheduler-rs test schemas) also carry copies of some `auth` tables (`auth.projects`, `auth.api_keys`). Propagate column changes they depend on.
- There are no usage summary tables in auth: usage lives in the products (Zion's `zion.usage` and its hourly rollup). Auth only holds `auth.api_key_replacements`, the flat lineage of recreated API keys that Solomon's `recreate_api_key` writes.

## Checks

| Change | Run |
|---|---|
| Go code | `make check-format` (or `make format`), `make lint` (vet, staticcheck, gosec, govulncheck), then the related tests |
| API surface | The above + `go generate ./client/admin` + `openapi.yaml` + README |
| Migrations | `make docker-test` (fresh DB, migrate, full test run) |
| Dependencies | `make vulncheck`, `go mod tidy` |

Never edit `CHANGELOG.md` (upstream history). Use the `release` skill for fork releases.

## Related skills

- `release`

## Project rules

Rules the user has set for this repository. They override the defaults above. Add an entry whenever the user states one (see "Keeping this skill current"), using the format `- YYYY-MM-DD: <rule>. <reason, if given>`.

- 2026-12-22: Refuse an `organization_id` when a person creates their own account, whatever the method. Only an invite or an admin request puts a new user in an organization. Reason: knowing an organization's ID must not be enough to join it.
- 2026-12-22: Until something is deployed, change a table, index or procedure by editing its original changeset in `liquibase_migrations/` (and in its copies), not by adding a new changeset. Upstream Go migrations in `migrations/` stay untouched. Reason: nothing is running yet and there is no data to migrate.
- 2026-11-19: Change files only with the Edit and Write tools, never through Bash (`sed`, `awk`, `python -c`, `tee`, heredocs). Reason: Bash edits skip the diff review and bypass permission checks.

## Keeping this skill current

This skill is versioned with the repository, so it must evolve with it. Update it **in the same change**, not as a follow-up, whenever:

- **Something changes:** layout, commands or Make targets, env vars, ports, generated artifacts, CI workflows, cross-repo contracts, or dependency pins. Also when you find a statement here that is wrong or stale.
- **The user sets a rule:** a preference, convention, or prohibition ("never use X", "always do Y", "don't touch Z", a frontend pattern to avoid). Record it under **Project rules** (in this file), with the date (YYYY-MM-DD) and the reason if given. Rules about how code is written go in the `development` skill. Rules about how versions ship go in the `release` skill.
- **You learn something reusable:** a pitfall you hit, a mistake a line here would have prevented, or a non-obvious procedure you worked out. Add it to the section it belongs to.
- **A task repeats:** if it is not covered by `development` or `release`, create a new skill at `.claude/skills/<kebab-name>/SKILL.md` (frontmatter `name` = the folder name, plus a `description` that says what it does and when to use it), and list it under "Related skills" in the `development` skill.

How to edit:

- Check every path, command, and target against the repo before writing it down.
- Keep it short. Edit the existing section instead of appending duplicates, and delete what is no longer true.
- Never record secrets, tokens, personal data, or one-off details of a single task.
- An explicit instruction from the user in the current conversation wins over a recorded rule. If they change a rule, update the entry.
- Tell the user in your final message which skill you changed and why. The skill file is part of this repository (often a git submodule), so include it when they ask you to commit.
