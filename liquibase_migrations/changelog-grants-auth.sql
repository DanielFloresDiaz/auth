--liquibase formatted sql logicalFilePath:changelog-grants-auth.sql

--changeset solomon.auth:grant:1 labels:auth context:auth
--comment: grant select, insert, update, delete on all api_keys in schema auth to roles
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".api_keys TO solomon_auth_user_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".api_keys FROM solomon_auth_user_role;

--changeset solomon.auth:grant:2 labels:auth context:auth
--comment: grant select on projects to solomon_auth_user_role
GRANT SELECT ON "auth".projects TO solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".projects FROM solomon_auth_user_role;

--changeset solomon.auth:grant:4 labels:auth context:auth
--comment: grant select on organizations to solomon_auth_user_role
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".organizations TO solomon_auth_user_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".organizations FROM solomon_auth_user_role;

--changeset solomon.auth:grant:4.1 labels:auth context:auth
--comment: grant select on organizations_config to solomon_auth_user_role
GRANT SELECT ON "auth".organizations_config TO solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".organizations_config FROM solomon_auth_user_role;

--changeset solomon.auth:grant:6 labels:auth context:auth
--comment: grant UPDATE on users to solomon_auth_admin_role
GRANT SELECT, UPDATE ON "auth".users TO solomon_auth_admin_role;
--rollback REVOKE UPDATE ON "auth".users FROM solomon_auth_admin_role;

--changeset solomon.auth:grant:7 labels:auth context:auth
--comment: grant INSERT, UPDATE on organizations_config to solomon_auth_admin_role
GRANT INSERT, UPDATE ON "auth".organizations_config TO solomon_auth_admin_role;
--rollback REVOKE INSERT, UPDATE ON "auth".organizations_config FROM solomon_auth_admin_role;

--changeset solomon.auth:grant:7.1 labels:auth context:auth
--comment: grant SELECT on organizations_periodic_limit to solomon_auth_user_role
GRANT SELECT ON "auth".organizations_periodic_limit TO solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".organizations_periodic_limit FROM solomon_auth_user_role;

--changeset solomon.auth:grant:7.2 labels:auth context:auth
--comment: grant SELECT on organizations_spend_credits to solomon_auth_user_role
GRANT SELECT ON "auth".organizations_spend_credits TO solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".organizations_spend_credits FROM solomon_auth_user_role;

--changeset solomon.auth:grant:7.2.1 labels:auth context:auth
--comment: grant SELECT, INSERT, UPDATE on organizations_credits_spent to solomon_auth_user_role
GRANT SELECT, INSERT, UPDATE ON "auth".organizations_credits_spent TO solomon_auth_user_role;
--rollback REVOKE INSERT, UPDATE ON "auth".organizations_credits_spent FROM solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".organizations_credits_spent FROM solomon_auth_user_role;

--changeset solomon.auth:grant:7.2.2 labels:auth context:auth
--comment: grant SELECT, INSERT, UPDATE on organizations_periodic_spent to solomon_auth_user_role
GRANT SELECT, INSERT, UPDATE ON "auth".organizations_periodic_spent TO solomon_auth_user_role;
--rollback REVOKE INSERT, UPDATE ON "auth".organizations_periodic_spent FROM solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".organizations_periodic_spent FROM solomon_auth_user_role;

--changeset solomon.auth:grant:7.3 labels:auth context:auth
--comment: grant INSERT, UPDATE on organizations_periodic_limit to solomon_auth_admin_role
GRANT INSERT, UPDATE ON "auth".organizations_periodic_limit TO solomon_auth_admin_role;
--rollback REVOKE INSERT, UPDATE ON "auth".organizations_periodic_limit FROM solomon_auth_admin_role;

--changeset solomon.auth:grant:7.4 labels:auth context:auth
--comment: grant INSERT, UPDATE on organizations_spend_credits to solomon_auth_admin_role
GRANT INSERT, UPDATE ON "auth".organizations_spend_credits TO solomon_auth_admin_role;
--rollback REVOKE INSERT, UPDATE ON "auth".organizations_spend_credits FROM solomon_auth_admin_role;

--changeset solomon.auth:grant:7.4.1 labels:auth context:auth
--comment: grant INSERT, UPDATE on organizations_credits_spent to solomon_auth_admin_role
GRANT INSERT, UPDATE ON "auth".organizations_credits_spent TO solomon_auth_admin_role;
--rollback REVOKE INSERT, UPDATE ON "auth".organizations_credits_spent FROM solomon_auth_admin_role;

--changeset solomon.auth:grant:7.4.2 labels:auth context:auth
--comment: grant INSERT, UPDATE on organizations_periodic_spent to solomon_auth_admin_role
GRANT INSERT, UPDATE ON "auth".organizations_periodic_spent TO solomon_auth_admin_role;
--rollback REVOKE INSERT, UPDATE ON "auth".organizations_periodic_spent FROM solomon_auth_admin_role;

--changeset solomon.auth:grant:8 labels:auth context:auth
--comment: grant SELECT on projects to rl_auth_user_role
GRANT SELECT ON "auth".projects TO rl_auth_user_role;
--rollback REVOKE SELECT ON "auth".projects FROM rl_auth_user_role;

--changeset solomon.auth:grant:10 labels:auth context:auth
--comment: grant api_key_replacements access (written on API key recreate, read by product usage analytics)
GRANT SELECT, INSERT, UPDATE ON "auth".api_key_replacements TO solomon_auth_user_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".api_key_replacements TO solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".api_key_replacements FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE ON "auth".api_key_replacements FROM solomon_auth_user_role;

--changeset solomon.auth:grant:11 labels:auth context:auth
--comment: grant SELECT on api_keys to rl_auth_user_role
GRANT SELECT ON "auth".api_keys TO rl_auth_user_role;
--rollback REVOKE SELECT ON "auth".api_keys FROM rl_auth_user_role;

--changeset solomon.auth:grant:12 labels:auth context:auth
--comment: grant whitelist request review access to solomon admins
GRANT SELECT, UPDATE ON "auth".whitelist_requests TO solomon_auth_admin_role;
--rollback REVOKE SELECT, UPDATE ON "auth".whitelist_requests FROM solomon_auth_admin_role;

--changeset solomon.auth:grant:12.1 labels:auth context:auth
--preconditions onFail:MARK_RAN
--precondition-sql-check expectedResult:1 SELECT COUNT(*) FROM pg_roles WHERE rolname = 'auth_admin'
--comment: grant whitelist inserts to auth_admin when that role exists
GRANT INSERT, SELECT ON "auth".whitelist_requests TO auth_admin;
--rollback REVOKE INSERT, SELECT ON "auth".whitelist_requests FROM auth_admin;

--changeset solomon.auth:grant:13 labels:auth context:auth
--preconditions onFail:MARK_RAN
--precondition-sql-check expectedResult:1 SELECT COUNT(*) FROM pg_roles WHERE rolname = 'auth_admin'
--comment: grant whitelist confirmation writes to auth_admin when that role exists
GRANT INSERT, SELECT, UPDATE, DELETE ON "auth".whitelist_confirmations TO auth_admin;
--rollback REVOKE INSERT, SELECT, UPDATE, DELETE ON "auth".whitelist_confirmations FROM auth_admin;

--changeset solomon.auth:grant:15 labels:auth context:auth
--comment: credit auto-buyout settings for the API and buyout requests for the scheduler
GRANT SELECT ON "auth".organizations_credit_auto_buyout TO solomon_auth_user_role;
GRANT SELECT, INSERT ON "auth".organizations_credit_buyout_requests TO solomon_auth_user_role;
GRANT SELECT, INSERT, UPDATE ON "auth".organizations_credit_auto_buyout TO solomon_auth_admin_role;
GRANT SELECT, INSERT, UPDATE ON "auth".organizations_credit_buyout_requests TO solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE ON "auth".organizations_credit_buyout_requests FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE ON "auth".organizations_credit_auto_buyout FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT ON "auth".organizations_credit_buyout_requests FROM solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".organizations_credit_auto_buyout FROM solomon_auth_user_role;

--changeset solomon.auth:grant:16 labels:auth context:auth
--comment: API key and client spend limit config (read by scheduler, managed by admin role) and runtime spent tables
GRANT USAGE ON TYPE "auth"."spend_limit_interval" TO solomon_auth_user_role;
GRANT SELECT ON "auth".api_key_spend_limits TO solomon_auth_user_role;
GRANT SELECT ON "auth".organization_client_spend_limits TO solomon_auth_user_role;
GRANT SELECT ON "auth".user_spend_limits TO solomon_auth_user_role;
GRANT SELECT, INSERT, UPDATE ON "auth".api_key_periodic_spent TO solomon_auth_user_role;
GRANT SELECT, INSERT, UPDATE ON "auth".api_key_total_spent TO solomon_auth_user_role;
GRANT SELECT, INSERT, UPDATE ON "auth".user_periodic_spent TO solomon_auth_user_role;
GRANT SELECT, INSERT, UPDATE ON "auth".user_total_spent TO solomon_auth_user_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".api_key_spend_limits TO solomon_auth_admin_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".organization_client_spend_limits TO solomon_auth_admin_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".user_spend_limits TO solomon_auth_admin_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".api_key_periodic_spent TO solomon_auth_admin_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".api_key_total_spent TO solomon_auth_admin_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".user_periodic_spent TO solomon_auth_admin_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".user_total_spent TO solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".user_total_spent FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".user_periodic_spent FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".api_key_total_spent FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".api_key_periodic_spent FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".user_spend_limits FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".organization_client_spend_limits FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".api_key_spend_limits FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE ON "auth".user_total_spent FROM solomon_auth_user_role;
--rollback REVOKE SELECT, INSERT, UPDATE ON "auth".user_periodic_spent FROM solomon_auth_user_role;
--rollback REVOKE SELECT, INSERT, UPDATE ON "auth".api_key_total_spent FROM solomon_auth_user_role;
--rollback REVOKE SELECT, INSERT, UPDATE ON "auth".api_key_periodic_spent FROM solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".user_spend_limits FROM solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".organization_client_spend_limits FROM solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".api_key_spend_limits FROM solomon_auth_user_role;
--rollback REVOKE USAGE ON TYPE "auth"."spend_limit_interval" FROM solomon_auth_user_role;

--changeset solomon.auth:grant:17 labels:auth context:auth
--comment: payments catalogs are readable by both API roles; only the admin role publishes and activates. Versions are never updated or deleted.
GRANT SELECT ON "auth".payments_catalog_versions TO solomon_auth_user_role;
GRANT SELECT ON "auth".payments_catalog_active TO solomon_auth_user_role;
GRANT SELECT, INSERT ON "auth".payments_catalog_versions TO solomon_auth_admin_role;
GRANT USAGE ON SEQUENCE "auth".payments_catalog_versions_id_seq TO solomon_auth_admin_role;
GRANT SELECT, INSERT, UPDATE ON "auth".payments_catalog_active TO solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE ON "auth".payments_catalog_active FROM solomon_auth_admin_role;
--rollback REVOKE USAGE ON SEQUENCE "auth".payments_catalog_versions_id_seq FROM solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT ON "auth".payments_catalog_versions FROM solomon_auth_admin_role;
--rollback REVOKE SELECT ON "auth".payments_catalog_active FROM solomon_auth_user_role;
--rollback REVOKE SELECT ON "auth".payments_catalog_versions FROM solomon_auth_user_role;

--changeset solomon.auth:grant:18 labels:auth context:auth
--comment: the Stripe webhook ledger is written by the admin role only (the webhook route has no user token)
GRANT SELECT, INSERT, UPDATE, DELETE ON "auth".stripe_webhook_events TO solomon_auth_admin_role;
--rollback REVOKE SELECT, INSERT, UPDATE, DELETE ON "auth".stripe_webhook_events FROM solomon_auth_admin_role;

