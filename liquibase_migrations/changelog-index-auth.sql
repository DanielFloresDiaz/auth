--liquibase formatted sql logicalFilePath:changelog-index-auth.sql

--changeset solomon.auth-index:2 labels:auth context:auth
--comment: create index on api_keys organization_id
CREATE INDEX IF NOT EXISTS api_keys_key_index ON "auth".api_keys (organization_id);
--rollback DROP INDEX "auth".api_keys_key_index;

--changeset solomon.auth-index:3 labels:auth context:auth
--comment: create index on organizations project_id
CREATE INDEX IF NOT EXISTS organizations_project_id_index ON "auth".organizations (project_id);
--rollback DROP INDEX "auth".organizations_project_id_index;

--changeset solomon.auth-index:4 labels:auth context:auth
--comment: create index on organizations admin_id
CREATE INDEX IF NOT EXISTS organizations_admin_id_index ON "auth".organizations (admin_id);
--rollback DROP INDEX "auth".organizations_admin_id_index;

--changeset solomon.auth-index:5 labels:auth context:auth
--comment: create index on projects name
CREATE UNIQUE INDEX IF NOT EXISTS projects_name_index ON "auth".projects (name);
--rollback DROP INDEX "auth".projects_name_index;

--changeset solomon.auth-index:6 labels:auth context:auth
--comment: create index on smtp_configs_organizations organization_id
CREATE INDEX IF NOT EXISTS smtp_configs_organizations_organization_id_index ON "auth".smtp_configs_organizations (organization_id);
--rollback DROP INDEX "auth".smtp_configs_organizations_organization_id_index;

--changeset solomon.auth-index:7 labels:auth context:auth
--comment: create index on smtp_configs_projects project_id
CREATE INDEX IF NOT EXISTS smtp_configs_projects_project_id_index ON "auth".smtp_configs_projects (project_id);
--rollback DROP INDEX "auth".smtp_configs_projects_project_id_index;

--changeset solomon.auth-index:8 labels:auth context:auth
--comment: create index on users organization_id
CREATE INDEX IF NOT EXISTS users_organization_id_index ON "auth".users (organization_id);
--rollback DROP INDEX "auth".users_organization_id_index;

--changeset solomon.auth-index:9 labels:auth context:auth
--comment: create index on users project_id
CREATE INDEX IF NOT EXISTS users_project_id_index ON "auth".users (project_id);
--rollback DROP INDEX "auth".users_project_id_index;

--changeset solomon.auth-index:10 labels:auth context:auth
--comment: create index on flow_state organization_id
CREATE INDEX IF NOT EXISTS flow_state_organization_id_index ON "auth".flow_state (organization_id);
--rollback DROP INDEX "auth".flow_state_organization_id_index;

--changeset solomon.auth-index:11 labels:auth context:auth
--comment: create index on flow_state project_id
CREATE INDEX IF NOT EXISTS flow_state_project_id_index ON "auth".flow_state (project_id);
--rollback DROP INDEX "auth".flow_state_project_id_index;

--changeset solomon.auth-index:12 labels:auth context:auth
--comment: create index on identities organization_id
CREATE INDEX IF NOT EXISTS identities_organization_id_index ON "auth".identities (organization_id);
--rollback DROP INDEX "auth".identities_organization_id_index;

--changeset solomon.auth-index:13 labels:auth context:auth
--comment: create index on identities project_id
CREATE INDEX IF NOT EXISTS identities_project_id_index ON "auth".identities (project_id);
--rollback DROP INDEX "auth".identities_project_id_index;

--changeset solomon.auth-index:14 labels:auth context:auth
--comment: one account per email and per phone in each project, SSO users excepted
CREATE UNIQUE INDEX IF NOT EXISTS users_email_project_unique ON "auth".users (lower(email), project_id) WHERE (is_sso_user = false);
CREATE UNIQUE INDEX IF NOT EXISTS users_phone_project_unique ON "auth".users (phone, project_id) WHERE (is_sso_user = false);
--rollback DROP INDEX "auth".users_phone_project_unique;
--rollback DROP INDEX "auth".users_email_project_unique;

--changeset solomon.auth-index:15 labels:auth context:auth
--comment: look up credit buyout requests by organization, newest first
CREATE INDEX IF NOT EXISTS organizations_credit_buyout_requests_organization_id_idx
    ON "auth".organizations_credit_buyout_requests (organization_id, created_at DESC);
--rollback DROP INDEX "auth".organizations_credit_buyout_requests_organization_id_idx;

--changeset solomon.auth-index:16 labels:auth context:auth
--comment: one pending or processing credit buyout per organization
CREATE UNIQUE INDEX IF NOT EXISTS organizations_credit_buyout_requests_open_idx
    ON "auth".organizations_credit_buyout_requests (organization_id)
    WHERE status IN ('pending', 'processing');
--rollback DROP INDEX "auth".organizations_credit_buyout_requests_open_idx;
