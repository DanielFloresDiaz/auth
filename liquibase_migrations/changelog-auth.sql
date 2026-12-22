--liquibase formatted sql logicalFilePath:changelog-auth.sql

--------------------------- enums ---------------------------
--changeset solomon.auth:2 labels:auth context:auth
--comment: create organization_roles enum
DO $$ BEGIN
CREATE TYPE "auth"."organization_roles" AS ENUM (
  'admin',
  'client',
  'api_key',
  'project_admin'
);
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;
--rollback DROP TYPE "auth"."organization_roles";

--changeset solomon.auth:3 labels:auth context:auth
--comment: create role permissions enum
DO $$ BEGIN
CREATE TYPE "auth"."role_permissions" AS ENUM (
);
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;
--rollback DROP TYPE "auth"."role_permissions";

--changeset solomon.auth:4 labels:auth context:auth
--comment: create projects table
CREATE TABLE IF NOT EXISTS "auth".projects (
	id uuid UNIQUE NOT NULL,
	name varchar(255) NOT NULL UNIQUE,
	description text NULL,
	rate_limits jsonb NULL,
	admin_id uuid NULL,
	created_at timestamptz DEFAULT current_timestamp,
	updated_at timestamptz DEFAULT current_timestamp,
	CONSTRAINT projects_pkey PRIMARY KEY (id)
);
--rollback DROP TABLE "auth".projects;

--changeset solomon.auth:5 labels:auth context:auth
--comment: create organizations table
CREATE TABLE IF NOT EXISTS "auth".organizations (
	id uuid UNIQUE NOT NULL,
	project_id uuid NOT NULL,
	admin_id uuid UNIQUE NOT NULL,
	name varchar(255) NULL,
	description text NULL,
	created_at timestamptz DEFAULT current_timestamp,
	updated_at timestamptz DEFAULT current_timestamp,
	CONSTRAINT organizations_project_id_fkey FOREIGN KEY (project_id) REFERENCES "auth".projects(id) ON DELETE CASCADE,
	CONSTRAINT organizations_admin_id_fkey FOREIGN KEY (admin_id) REFERENCES "auth".users(id),
	CONSTRAINT organizations_pkey PRIMARY KEY (id)
);
--rollback DROP TABLE "auth".organizations;

--changeset solomon.auth:5.1 labels:auth context:auth
--comment: create organizations_config table (tier and customer price policy)
CREATE TABLE IF NOT EXISTS "auth".organizations_config (
	organization_id uuid NOT NULL,
	project_id uuid NOT NULL,
	tier text NOT NULL DEFAULT 'free',
	admin_tier_model "public".tier_models NOT NULL DEFAULT 'low',
	admin_tier_time "public".tier_times NOT NULL DEFAULT 'low',
	admin_tier_usage "public".tier_usages NOT NULL DEFAULT 'low',
	client_tier_model "public".tier_models NOT NULL DEFAULT 'low',
	client_tier_time "public".tier_times NOT NULL DEFAULT 'low',
	client_tier_usage "public".tier_usages NOT NULL DEFAULT 'low',
	commission real NOT NULL DEFAULT 0,
	disable_cached_tokens boolean NOT NULL DEFAULT false,
	created_at timestamptz DEFAULT current_timestamp,
	updated_at timestamptz DEFAULT current_timestamp,
	CONSTRAINT organizations_config_pkey PRIMARY KEY (organization_id, project_id),
	CONSTRAINT organizations_config_project_id_fkey FOREIGN KEY (project_id) REFERENCES "auth".projects(id) ON DELETE CASCADE
);
--rollback DROP TABLE "auth".organizations_config;

--changeset solomon.auth:6 labels:auth context:auth
--comment: create smtp_configs_organizations table
CREATE TABLE IF NOT EXISTS "auth".smtp_configs_organizations (
	id serial UNIQUE NOT NULL,
	organization_id uuid NOT NULL,
	domain varchar(255) NULL,
	created_at timestamptz DEFAULT current_timestamp,
	updated_at timestamptz DEFAULT current_timestamp,
	CONSTRAINT smtp_configs_organizations_pkey PRIMARY KEY (id),
	CONSTRAINT smtp_configs_organizations_id_fkey FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
	CONSTRAINT smtp_configs_domain_organization_id_unique UNIQUE (domain, organization_id)
);
--rollback DROP TABLE "auth".smtp_configs_organizations;

--changeset solomon.auth:7 labels:auth context:auth
--comment: create smtp_configs_projects table
CREATE TABLE IF NOT EXISTS "auth".smtp_configs_projects (
	id bigserial UNIQUE NOT NULL,
	project_id uuid UNIQUE NOT NULL,
	domain varchar(255) NULL,
	created_at timestamptz DEFAULT current_timestamp,
	updated_at timestamptz DEFAULT current_timestamp,
	CONSTRAINT smtp_configs_projects_pkey PRIMARY KEY (id),
	CONSTRAINT smtp_configs_projects_id_fkey FOREIGN KEY (project_id) REFERENCES "auth".projects(id) ON DELETE CASCADE,
	CONSTRAINT smtp_configs_domain_project_id_unique UNIQUE (domain, project_id)
);
--rollback DROP TABLE "auth".smtp_configs_projects;

--changeset solomon.auth:8 labels:auth context:auth
--comment: create organization_roles_permissions table
CREATE TABLE IF NOT EXISTS "auth".organization_roles_permissions (
	id serial unique NOT NULL,
	organization_role "auth".organization_roles NOT NULL,
	permissions "auth".role_permissions NOT NULL,
	created_at timestamptz DEFAULT current_timestamp,
	updated_at timestamptz DEFAULT current_timestamp,
	CONSTRAINT organization_roles_permissions_organization_role_permission_unique UNIQUE (organization_role, permissions),
	CONSTRAINT organization_roles_permissions_pkey PRIMARY KEY (id)
);
--rollback DROP TABLE "auth".organization_roles_permissions;

--changeset solomon.auth:12 labels:auth context:auth
--comment: create api_keys table
CREATE TABLE IF NOT EXISTS "auth".api_keys (
	id uuid UNIQUE NOT NULL,
	organization_id uuid NOT NULL,
	project_id uuid NOT NULL,
	name text NOT NULL,
	tier_model "public".tier_models NOT NULL DEFAULT 'low',
	tier_time "public".tier_times NOT NULL DEFAULT 'low',
	tier_usage "public".tier_usages NOT NULL DEFAULT 'low',
	"key" text UNIQUE NOT NULL,
	iat timestamptz NOT NULL,
	exp timestamptz NOT NULL,
	created_at timestamptz DEFAULT current_timestamp,
	updated_at timestamptz DEFAULT current_timestamp,
	CONSTRAINT api_keys_user_id_fkey FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
	CONSTRAINT api_keys_pkey PRIMARY KEY (id)
);
--rollback DROP TABLE "auth".api_keys;

--changeset solomon.auth:12.1 labels:auth context:auth
--comment: create spend_limit_status enum
CREATE TYPE "auth"."spend_limit_status" AS ENUM ('active', 'non_active', 'pending_cancellation');
--rollback DROP TYPE "auth"."spend_limit_status";

--changeset solomon.auth:12.2 labels:auth context:auth
--comment: create period_interval enum
CREATE TYPE "auth"."period_interval" AS ENUM ('monthly', 'quarterly', 'annual');
--rollback DROP TYPE "auth"."period_interval";

--changeset solomon.auth:12.2.1 labels:auth context:auth
--comment: create subscription_kind enum
CREATE TYPE "auth"."subscription_kind" AS ENUM ('prepaid', 'billing');
--rollback DROP TYPE "auth"."subscription_kind";

--changeset solomon.auth:12.3 labels:auth context:auth
--comment: create credit_status enum
CREATE TYPE "auth"."credit_status" AS ENUM ('active', 'disabled');
--rollback DROP TYPE "auth"."credit_status";

--changeset solomon.auth:14 labels:auth context:auth splitStatements:false
--comment: alter table auth.users
ALTER TABLE "auth".users ADD COLUMN IF NOT EXISTS organization_id uuid NULL;
ALTER TABLE "auth".users ADD COLUMN IF NOT EXISTS project_id uuid NOT NULL;
ALTER TABLE "auth".users ADD COLUMN IF NOT EXISTS organization_role "auth".organization_roles NOT NULL DEFAULT 'client';
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_project_id_fkey') THEN
        ALTER TABLE "auth".users ADD CONSTRAINT users_project_id_fkey FOREIGN KEY (project_id) REFERENCES "auth".projects (id) ON DELETE CASCADE;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_organization_id_fkey') THEN
        ALTER TABLE "auth".users ADD CONSTRAINT users_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES "auth".organizations (id) ON DELETE CASCADE;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_email_organization_id_unique') THEN
        ALTER TABLE "auth".users ADD CONSTRAINT users_email_organization_id_unique UNIQUE (email, organization_id);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_email_project_id_unique') THEN
        ALTER TABLE "auth".users ADD CONSTRAINT users_email_project_id_unique UNIQUE (email, project_id);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_phone_organization_id_unique') THEN
        ALTER TABLE "auth".users ADD CONSTRAINT users_phone_organization_id_unique UNIQUE (phone, organization_id);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_phone_project_id_unique') THEN
        ALTER TABLE "auth".users ADD CONSTRAINT users_phone_project_id_unique UNIQUE (phone, project_id);
    END IF;
END $$;
--rollback ALTER TABLE "auth".users
--rollback DROP COLUMN organization_id
--rollback DROP COLUMN project_id
--rollback DROP COLUMN organization_role
--rollback DROP CONSTRAINT users_project_id_fkey
--rollback DROP CONSTRAINT users_organization_id_fkey
--rollback DROP CONSTRAINT users_email_organization_id_unique
--rollback DROP CONSTRAINT users_email_project_id_unique
--rollback DROP CONSTRAINT users_phone_organization_id_unique
--rollback DROP CONSTRAINT users_phone_project_id_unique

--changeset solomon.auth:15 labels:auth context:auth splitStatements:false
--comment: alter table auth.flow_state
ALTER TABLE "auth".flow_state ADD COLUMN IF NOT EXISTS organization_id uuid NULL;
ALTER TABLE "auth".flow_state ADD COLUMN IF NOT EXISTS project_id uuid NOT NULL;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'flow_state_organization_id_fkey') THEN
        ALTER TABLE "auth".flow_state ADD CONSTRAINT flow_state_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES "auth".organizations (id);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'flow_state_project_id_fkey') THEN
        ALTER TABLE "auth".flow_state ADD CONSTRAINT flow_state_project_id_fkey FOREIGN KEY (project_id) REFERENCES "auth".projects (id);
    END IF;
END $$;
--rollback ALTER TABLE "auth".flow_state
--rollback DROP COLUMN organization_id
--rollback DROP COLUMN project_id
--rollback DROP CONSTRAINT flow_state_organization_id_fkey
--rollback DROP CONSTRAINT flow_state_project_id_fkey

--changeset solomon.auth:16 labels:auth context:auth splitStatements:false
--comment: alter table auth.identitites
ALTER TABLE "auth".identities ADD COLUMN IF NOT EXISTS organization_id uuid NULL;
ALTER TABLE "auth".identities ADD COLUMN IF NOT EXISTS project_id uuid NOT NULL;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'identities_organization_id_fkey') THEN
        ALTER TABLE "auth".identities ADD CONSTRAINT identities_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES "auth".organizations (id) ON DELETE CASCADE;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'identities_project_id_fkey') THEN
        ALTER TABLE "auth".identities ADD CONSTRAINT identities_project_id_fkey FOREIGN KEY (project_id) REFERENCES "auth".projects (id) ON DELETE CASCADE;
    END IF;
END $$;
--rollback ALTER TABLE "auth".identities
--rollback DROP COLUMN organization_id
--rollback DROP COLUMN project_id
--rollback DROP CONSTRAINT identities_organization_id_fkey
--rollback DROP CONSTRAINT identities_project_id_fkey
--rollback DROP TRIGGER prevent_set_both_organization_and_project

--changeset solomon.auth:18 labels:auth context:auth
--comment: Drop unique constraint for users
ALTER TABLE "auth".users DROP CONSTRAINT IF EXISTS users_email_organization_id_unique;
ALTER TABLE "auth".users DROP CONSTRAINT IF EXISTS users_email_project_id_unique;
ALTER TABLE "auth".users DROP CONSTRAINT IF EXISTS users_phone_organization_id_unique;
ALTER TABLE "auth".users DROP CONSTRAINT IF EXISTS users_phone_project_id_unique;
--rollback ALTER TABLE "auth".users ADD CONSTRAINT users_email_organization_id_unique UNIQUE (email, organization_id);
--rollback ALTER TABLE "auth".users ADD CONSTRAINT users_email_project_id_unique UNIQUE (email, project_id);
--rollback ALTER TABLE "auth".users ADD CONSTRAINT users_phone_organization_id_unique UNIQUE (phone, organization_id);
--rollback ALTER TABLE "auth".users ADD CONSTRAINT users_phone_project_id_unique UNIQUE (phone, project_id);

--changeset solomon.auth:19 labels:auth context:auth splitStatements:false
--comment: Add uniqueness constraint for users -> email, project_id, organization_id and phone, project_id, organization_id
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_email_project_id_org_unique') THEN
        ALTER TABLE "auth".users ADD CONSTRAINT users_email_project_id_org_unique UNIQUE (email, project_id, organization_id);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_phone_project_id_org_unique') THEN
        ALTER TABLE "auth".users ADD CONSTRAINT users_phone_project_id_org_unique UNIQUE (phone, project_id, organization_id);
    END IF;
END $$;
--rollback ALTER TABLE "auth".users DROP CONSTRAINT IF EXISTS users_email_project_id_org_unique;
--rollback ALTER TABLE "auth".users DROP CONSTRAINT IF EXISTS users_phone_project_id_org_unique;

--changeset solomon.auth:20 labels:auth context:auth
--comment: Add uniqueness constraint for users with NULL organization_id and same email, project_id and phone, project_id
CREATE UNIQUE INDEX IF NOT EXISTS users_email_project_id_org_null_unique 
ON "auth".users (email, project_id) 
WHERE organization_id IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS users_phone_project_id_org_null_unique
ON "auth".users (phone, project_id)
WHERE organization_id IS NULL;
--rollback DROP INDEX IF EXISTS "auth".users_email_project_id_org_null_unique;

--changeset solomon.auth:21 labels:auth context:auth
--comment: Replace global identities unique constraint with project-scoped one to allow the same external identity to sign in to multiple projects
ALTER TABLE "auth".identities DROP CONSTRAINT IF EXISTS identities_provider_id_provider_unique;
ALTER TABLE "auth".identities ADD CONSTRAINT identities_provider_id_provider_project_id_unique UNIQUE (provider_id, provider, project_id);
--rollback ALTER TABLE "auth".identities DROP CONSTRAINT IF EXISTS identities_provider_id_provider_project_id_unique;
--rollback ALTER TABLE "auth".identities ADD CONSTRAINT identities_provider_id_provider_unique UNIQUE (provider_id, provider);

--changeset solomon.auth:22 labels:auth context:auth
--comment: create organizations_periodic_limit table
CREATE TABLE IF NOT EXISTS "auth".organizations_periodic_limit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    subscription_kind "auth".subscription_kind NOT NULL DEFAULT 'prepaid',
    amount real NOT NULL CHECK (amount > 0),
    period_interval "auth".period_interval NOT NULL DEFAULT 'monthly',
    period_start timestamptz NOT NULL,
    status "auth".spend_limit_status NOT NULL DEFAULT 'non_active',
    cancel_at_period_end boolean NOT NULL DEFAULT false,
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT organizations_periodic_limit_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
    CONSTRAINT organizations_periodic_limit_org_kind_unique UNIQUE (organization_id, subscription_kind)
);
CREATE INDEX IF NOT EXISTS organizations_periodic_limit_organization_id_idx
    ON "auth".organizations_periodic_limit (organization_id);
--rollback DROP TABLE "auth".organizations_periodic_limit;

--changeset solomon.auth:23 labels:auth context:auth
--comment: create organizations_spend_credits table
CREATE TABLE IF NOT EXISTS "auth".organizations_spend_credits (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL UNIQUE,
    amount real NOT NULL CHECK (amount >= 0),
    expires_at timestamptz NOT NULL,
    status "auth".credit_status NOT NULL DEFAULT 'active',
    last_added_at timestamptz NOT NULL DEFAULT current_timestamp,
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT organizations_spend_credits_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE
);
--rollback DROP TABLE "auth".organizations_spend_credits;

--changeset solomon.auth:24 labels:auth context:auth
--comment: normalize organizations_periodic_limit period_start to 1st of month
UPDATE auth.organizations_periodic_limit
SET period_start = date_trunc('month', period_start AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'
WHERE period_start IS NOT NULL;
--rollback SELECT 1;

--changeset solomon.auth:25.1 labels:auth context:auth
--comment: create organizations_credits_spent table
CREATE TABLE IF NOT EXISTS "auth".organizations_credits_spent (
    organization_id uuid PRIMARY KEY,
    amount_spent real NOT NULL DEFAULT 0,
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT organizations_credits_spent_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE
);
--rollback DROP TABLE "auth".organizations_credits_spent;

--changeset solomon.auth:25.2 labels:auth context:auth
--comment: create organizations_periodic_spent table
CREATE TABLE IF NOT EXISTS "auth".organizations_periodic_spent (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    subscription_kind "auth".subscription_kind NOT NULL,
    period tstzrange NOT NULL,
    amount_spent real NOT NULL DEFAULT 0,
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT organizations_periodic_spent_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
    CONSTRAINT organizations_periodic_spent_org_kind_period_unique
        UNIQUE (organization_id, subscription_kind, period)
);
--rollback DROP TABLE "auth".organizations_periodic_spent;

--changeset solomon.auth:26 labels:auth context:auth
--comment: create api_key_replacements table (lineage of recreated API keys, so usage history follows the current key)
CREATE TABLE IF NOT EXISTS "auth".api_key_replacements (
    old_api_key_id uuid PRIMARY KEY,
    new_api_key_id uuid NOT NULL,
    organization_id uuid NOT NULL,
    project_id uuid NOT NULL,
    replaced_at timestamptz NOT NULL DEFAULT current_timestamp,
    CONSTRAINT api_key_replacements_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
    CONSTRAINT api_key_replacements_project_id_fkey
        FOREIGN KEY (project_id) REFERENCES "auth".projects(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS api_key_replacements_new_api_key_id_idx
    ON "auth".api_key_replacements (new_api_key_id);
CREATE INDEX IF NOT EXISTS api_key_replacements_organization_id_idx
    ON "auth".api_key_replacements (organization_id);
--rollback DROP TABLE "auth".api_key_replacements;

--changeset solomon.auth:30 labels:auth context:auth
--comment: add zero data retention (zdr) flag to organizations
ALTER TABLE "auth".organizations ADD COLUMN IF NOT EXISTS zdr boolean NOT NULL DEFAULT false;
--rollback ALTER TABLE "auth".organizations DROP COLUMN IF EXISTS zdr;

--changeset solomon.auth:32 labels:auth context:auth
--comment: allow project admins to enable organization client invites
ALTER TABLE "auth".organizations ADD COLUMN IF NOT EXISTS invites_enabled boolean NOT NULL DEFAULT false;
--rollback ALTER TABLE "auth".organizations DROP COLUMN IF EXISTS invites_enabled;

--changeset solomon.auth:33 labels:auth context:auth
--comment: store per-project whitelist requests and their JSON answers
DO $$ BEGIN
CREATE TYPE "auth"."whitelist_request_status" AS ENUM (
  'pending',
  'viewed',
  'accepted',
  'rejected'
);
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;
CREATE TABLE IF NOT EXISTS "auth".whitelist_requests (
	id uuid NOT NULL,
	project_id uuid NOT NULL,
	email varchar(320) NOT NULL,
	answers jsonb NOT NULL DEFAULT '{}'::jsonb,
	status "auth"."whitelist_request_status" NOT NULL DEFAULT 'pending',
	invited_user_id uuid NULL,
	created_at timestamptz NOT NULL DEFAULT current_timestamp,
	updated_at timestamptz NOT NULL DEFAULT current_timestamp,
	viewed_at timestamptz NULL,
	accepted_at timestamptz NULL,
	rejected_at timestamptz NULL,
	CONSTRAINT whitelist_requests_pkey PRIMARY KEY (id),
	CONSTRAINT whitelist_requests_project_id_fkey FOREIGN KEY (project_id) REFERENCES "auth".projects(id) ON DELETE CASCADE,
	CONSTRAINT whitelist_requests_invited_user_id_fkey FOREIGN KEY (invited_user_id) REFERENCES "auth".users(id) ON DELETE SET NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS whitelist_requests_open_email_idx
	ON "auth".whitelist_requests (project_id, lower(email))
	WHERE status IN ('pending', 'viewed', 'accepted');
CREATE INDEX IF NOT EXISTS whitelist_requests_project_status_created_idx
	ON "auth".whitelist_requests (project_id, status, created_at);
--rollback DROP INDEX IF EXISTS "auth".whitelist_requests_project_status_created_idx;
--rollback DROP INDEX IF EXISTS "auth".whitelist_requests_open_email_idx;
--rollback DROP TABLE IF EXISTS "auth".whitelist_requests;
--rollback DROP TYPE IF EXISTS "auth"."whitelist_request_status";

--changeset solomon.auth:34 labels:auth context:auth
--comment: one whitelist request per project and email, including rejected requests
DROP INDEX IF EXISTS "auth".whitelist_requests_open_email_idx;
CREATE UNIQUE INDEX IF NOT EXISTS whitelist_requests_email_idx
	ON "auth".whitelist_requests (project_id, lower(email));
--rollback DROP INDEX IF EXISTS "auth".whitelist_requests_email_idx;
--rollback CREATE UNIQUE INDEX IF NOT EXISTS whitelist_requests_open_email_idx ON "auth".whitelist_requests (project_id, lower(email)) WHERE status IN ('pending', 'viewed', 'accepted');

--changeset solomon.auth:35 labels:auth context:auth
--comment: delete whitelist requests when the invited user is deleted
ALTER TABLE "auth".whitelist_requests DROP CONSTRAINT IF EXISTS whitelist_requests_invited_user_id_fkey;
ALTER TABLE "auth".whitelist_requests
	ADD CONSTRAINT whitelist_requests_invited_user_id_fkey
	FOREIGN KEY (invited_user_id) REFERENCES "auth".users(id) ON DELETE CASCADE;
--rollback ALTER TABLE "auth".whitelist_requests DROP CONSTRAINT IF EXISTS whitelist_requests_invited_user_id_fkey;
--rollback ALTER TABLE "auth".whitelist_requests ADD CONSTRAINT whitelist_requests_invited_user_id_fkey FOREIGN KEY (invited_user_id) REFERENCES "auth".users(id) ON DELETE SET NULL;

--changeset solomon.auth:36 labels:auth context:auth
--comment: store unconfirmed whitelist submissions until the inbox is verified
CREATE TABLE IF NOT EXISTS "auth".whitelist_confirmations (
	id uuid NOT NULL,
	project_id uuid NOT NULL,
	email varchar(320) NOT NULL,
	answers jsonb NOT NULL DEFAULT '{}'::jsonb,
	token_hash text NOT NULL,
	sent_at timestamptz NOT NULL DEFAULT current_timestamp,
	CONSTRAINT whitelist_confirmations_pkey PRIMARY KEY (id),
	CONSTRAINT whitelist_confirmations_project_id_fkey FOREIGN KEY (project_id) REFERENCES "auth".projects(id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX IF NOT EXISTS whitelist_confirmations_project_email_idx
	ON "auth".whitelist_confirmations (project_id, lower(email));
CREATE UNIQUE INDEX IF NOT EXISTS whitelist_confirmations_token_hash_idx
	ON "auth".whitelist_confirmations (token_hash);
--rollback DROP INDEX IF EXISTS "auth".whitelist_confirmations_token_hash_idx;
--rollback DROP INDEX IF EXISTS "auth".whitelist_confirmations_project_email_idx;
--rollback DROP TABLE IF EXISTS "auth".whitelist_confirmations;

--changeset solomon.auth:38 labels:auth context:auth
--comment: add api_key_status and status column on api_keys
DO $$ BEGIN
CREATE TYPE "auth"."api_key_status" AS ENUM (
  'active',
  'disabled'
);
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;
ALTER TABLE "auth".api_keys
  ADD COLUMN IF NOT EXISTS status "auth".api_key_status NOT NULL DEFAULT 'active';
--rollback ALTER TABLE "auth".api_keys DROP COLUMN IF EXISTS status;
--rollback DROP TYPE IF EXISTS "auth"."api_key_status";

--changeset solomon.auth:39 labels:auth context:auth
--comment: add banned to api_key_status enum
ALTER TYPE "auth"."api_key_status" ADD VALUE IF NOT EXISTS 'banned';
--rollback empty

--changeset solomon.auth:40 labels:auth context:auth
--comment: organization credit auto-buyout settings and the scheduler buyout queue
DO $$ BEGIN
CREATE TYPE "auth"."credit_buyout_status" AS ENUM (
  'pending',
  'processing',
  'succeeded',
  'failed',
  'skipped'
);
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;
CREATE TABLE IF NOT EXISTS "auth".organizations_credit_auto_buyout (
    organization_id uuid PRIMARY KEY,
    enabled boolean NOT NULL DEFAULT false,
    threshold real NOT NULL DEFAULT 10 CHECK (threshold >= 10),
    credits integer NOT NULL CHECK (credits >= 5 AND credits % 5 = 0),
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT organizations_credit_auto_buyout_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS "auth".organizations_credit_buyout_requests (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    credits integer NOT NULL CHECK (credits >= 5 AND credits % 5 = 0),
    status "auth".credit_buyout_status NOT NULL DEFAULT 'pending',
    stripe_invoice_id text NULL,
    error text NULL,
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT organizations_credit_buyout_requests_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE
);
--rollback DROP TABLE IF EXISTS "auth".organizations_credit_buyout_requests;
--rollback DROP TABLE IF EXISTS "auth".organizations_credit_auto_buyout;
--rollback DROP TYPE IF EXISTS "auth"."credit_buyout_status";

--changeset solomon.auth:41 labels:auth context:auth
--comment: store the card collected for automatic buyout and require a new opt-in
ALTER TABLE "auth".organizations_credit_auto_buyout
    ADD COLUMN IF NOT EXISTS stripe_payment_method_id text NULL;
UPDATE "auth".organizations_credit_auto_buyout
    SET enabled = false, updated_at = current_timestamp
    WHERE enabled = true;
--rollback ALTER TABLE "auth".organizations_credit_auto_buyout DROP COLUMN IF EXISTS stripe_payment_method_id;

--changeset solomon.auth:42 labels:auth context:auth
--comment: per-API-key spend limits and organization-default / per-client spend limits
DO $$ BEGIN
CREATE TYPE "auth"."spend_limit_interval" AS ENUM (
  'daily',
  'weekly',
  'monthly',
  'quarterly',
  'annual'
);
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

CREATE TABLE IF NOT EXISTS "auth".api_key_spend_limits (
    api_key_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    project_id uuid NOT NULL,
    periodic_amount real NULL CHECK (periodic_amount IS NULL OR periodic_amount >= 0),
    period_interval "auth".spend_limit_interval NULL,
    period_start timestamptz NULL,
    total_amount real NULL CHECK (total_amount IS NULL OR total_amount >= 0),
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT api_key_spend_limits_api_key_id_fkey
        FOREIGN KEY (api_key_id) REFERENCES "auth".api_keys(id) ON DELETE CASCADE,
    CONSTRAINT api_key_spend_limits_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
    CONSTRAINT api_key_spend_limits_project_id_fkey
        FOREIGN KEY (project_id) REFERENCES "auth".projects(id) ON DELETE CASCADE,
    CONSTRAINT api_key_spend_limits_periodic_tuple_check
        CHECK (
            (periodic_amount IS NULL AND period_interval IS NULL AND period_start IS NULL)
            OR (periodic_amount IS NOT NULL AND period_interval IS NOT NULL AND period_start IS NOT NULL)
        ),
    CONSTRAINT api_key_spend_limits_has_limit_check
        CHECK (periodic_amount IS NOT NULL OR total_amount IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS api_key_spend_limits_org_updated_idx
    ON "auth".api_key_spend_limits (organization_id, updated_at);

CREATE TABLE IF NOT EXISTS "auth".api_key_periodic_spent (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    api_key_id uuid NOT NULL,
    organization_id uuid NOT NULL,
    period tstzrange NOT NULL,
    amount_spent real NOT NULL DEFAULT 0,
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT api_key_periodic_spent_api_key_id_fkey
        FOREIGN KEY (api_key_id) REFERENCES "auth".api_keys(id) ON DELETE CASCADE,
    CONSTRAINT api_key_periodic_spent_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
    CONSTRAINT api_key_periodic_spent_key_period_unique
        UNIQUE (api_key_id, period)
);
CREATE INDEX IF NOT EXISTS api_key_periodic_spent_org_idx
    ON "auth".api_key_periodic_spent (organization_id);

CREATE TABLE IF NOT EXISTS "auth".api_key_total_spent (
    api_key_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    amount_spent real NOT NULL DEFAULT 0,
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT api_key_total_spent_api_key_id_fkey
        FOREIGN KEY (api_key_id) REFERENCES "auth".api_keys(id) ON DELETE CASCADE,
    CONSTRAINT api_key_total_spent_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS api_key_total_spent_org_idx
    ON "auth".api_key_total_spent (organization_id);

CREATE TABLE IF NOT EXISTS "auth".organization_client_spend_limits (
    organization_id uuid PRIMARY KEY,
    project_id uuid NOT NULL,
    periodic_amount real NULL CHECK (periodic_amount IS NULL OR periodic_amount >= 0),
    period_interval "auth".spend_limit_interval NULL,
    period_start timestamptz NULL,
    total_amount real NULL CHECK (total_amount IS NULL OR total_amount >= 0),
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT organization_client_spend_limits_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
    CONSTRAINT organization_client_spend_limits_project_id_fkey
        FOREIGN KEY (project_id) REFERENCES "auth".projects(id) ON DELETE CASCADE,
    CONSTRAINT organization_client_spend_limits_periodic_tuple_check
        CHECK (
            (periodic_amount IS NULL AND period_interval IS NULL AND period_start IS NULL)
            OR (periodic_amount IS NOT NULL AND period_interval IS NOT NULL AND period_start IS NOT NULL)
        ),
    CONSTRAINT organization_client_spend_limits_has_limit_check
        CHECK (periodic_amount IS NOT NULL OR total_amount IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS organization_client_spend_limits_org_updated_idx
    ON "auth".organization_client_spend_limits (organization_id, updated_at);

CREATE TABLE IF NOT EXISTS "auth".user_spend_limits (
    user_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    project_id uuid NOT NULL,
    periodic_amount real NULL CHECK (periodic_amount IS NULL OR periodic_amount >= 0),
    period_interval "auth".spend_limit_interval NULL,
    period_start timestamptz NULL,
    total_amount real NULL CHECK (total_amount IS NULL OR total_amount >= 0),
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT user_spend_limits_user_id_fkey
        FOREIGN KEY (user_id) REFERENCES "auth".users(id) ON DELETE CASCADE,
    CONSTRAINT user_spend_limits_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
    CONSTRAINT user_spend_limits_project_id_fkey
        FOREIGN KEY (project_id) REFERENCES "auth".projects(id) ON DELETE CASCADE,
    CONSTRAINT user_spend_limits_periodic_tuple_check
        CHECK (
            (periodic_amount IS NULL AND period_interval IS NULL AND period_start IS NULL)
            OR (periodic_amount IS NOT NULL AND period_interval IS NOT NULL AND period_start IS NOT NULL)
        )
);
CREATE INDEX IF NOT EXISTS user_spend_limits_org_updated_idx
    ON "auth".user_spend_limits (organization_id, updated_at);

CREATE TABLE IF NOT EXISTS "auth".user_periodic_spent (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    organization_id uuid NOT NULL,
    period tstzrange NOT NULL,
    amount_spent real NOT NULL DEFAULT 0,
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT user_periodic_spent_user_id_fkey
        FOREIGN KEY (user_id) REFERENCES "auth".users(id) ON DELETE CASCADE,
    CONSTRAINT user_periodic_spent_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE,
    CONSTRAINT user_periodic_spent_user_period_unique
        UNIQUE (user_id, period)
);
CREATE INDEX IF NOT EXISTS user_periodic_spent_org_idx
    ON "auth".user_periodic_spent (organization_id);

CREATE TABLE IF NOT EXISTS "auth".user_total_spent (
    user_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    amount_spent real NOT NULL DEFAULT 0,
    created_at timestamptz DEFAULT current_timestamp,
    updated_at timestamptz DEFAULT current_timestamp,
    CONSTRAINT user_total_spent_user_id_fkey
        FOREIGN KEY (user_id) REFERENCES "auth".users(id) ON DELETE CASCADE,
    CONSTRAINT user_total_spent_organization_id_fkey
        FOREIGN KEY (organization_id) REFERENCES "auth".organizations(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS user_total_spent_org_idx
    ON "auth".user_total_spent (organization_id);
--rollback DROP TABLE IF EXISTS "auth".user_total_spent;
--rollback DROP TABLE IF EXISTS "auth".user_periodic_spent;
--rollback DROP TABLE IF EXISTS "auth".user_spend_limits;
--rollback DROP TABLE IF EXISTS "auth".organization_client_spend_limits;
--rollback DROP TABLE IF EXISTS "auth".api_key_total_spent;
--rollback DROP TABLE IF EXISTS "auth".api_key_periodic_spent;
--rollback DROP TABLE IF EXISTS "auth".api_key_spend_limits;
--rollback DROP TYPE IF EXISTS "auth"."spend_limit_interval";

--changeset solomon.auth:43 labels:auth context:auth
--comment: versioned payments catalogs (immutable documents) and the active version per catalog key
CREATE TABLE IF NOT EXISTS "auth".payments_catalog_versions (
    id bigserial PRIMARY KEY,
    catalog_key text NOT NULL CHECK (catalog_key <> ''),
    version integer NOT NULL CHECK (version > 0),
    document jsonb NOT NULL,
    checksum text NOT NULL,
    note text NULL,
    created_by uuid NULL,
    created_at timestamptz NOT NULL DEFAULT current_timestamp,
    CONSTRAINT payments_catalog_versions_key_version_unique
        UNIQUE (catalog_key, version)
);
CREATE TABLE IF NOT EXISTS "auth".payments_catalog_active (
    catalog_key text PRIMARY KEY,
    version_id bigint NOT NULL,
    activated_by uuid NULL,
    activated_at timestamptz NOT NULL DEFAULT current_timestamp,
    CONSTRAINT payments_catalog_active_version_id_fkey
        FOREIGN KEY (version_id) REFERENCES "auth".payments_catalog_versions(id)
);
--rollback DROP TABLE IF EXISTS "auth".payments_catalog_active;
--rollback DROP TABLE IF EXISTS "auth".payments_catalog_versions;

--changeset solomon.auth:44 labels:auth context:auth
--comment: Stripe webhook event ledger, so each event is applied once across every process that receives it
CREATE TABLE IF NOT EXISTS "auth".stripe_webhook_events (
    event_id text PRIMARY KEY CHECK (event_id <> ''),
    event_type text NOT NULL,
    status text NOT NULL CHECK (status IN ('processing', 'done', 'failed')),
    attempts integer NOT NULL DEFAULT 1 CHECK (attempts > 0),
    error text NULL,
    received_at timestamptz NOT NULL DEFAULT current_timestamp,
    updated_at timestamptz NOT NULL DEFAULT current_timestamp
);
CREATE INDEX IF NOT EXISTS stripe_webhook_events_received_at_idx ON "auth".stripe_webhook_events (received_at);
--rollback DROP TABLE IF EXISTS "auth".stripe_webhook_events;
