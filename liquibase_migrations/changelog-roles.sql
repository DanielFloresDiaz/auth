--liquibase formatted sql logicalFilePath:changelog-roles.sql

--changeset solomon.auth:roles:1 labels:auth context:auth splitStatements:false
--comment: create non-login auth roles, role hierarchy, schema usage, grant memberships to existing login users, and BYPASSRLS for solomon_admin and zion_admin
DO $$
DECLARE
  v_user text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'solomon_auth_admin_role') THEN
    CREATE ROLE solomon_auth_admin_role;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'solomon_auth_user_role') THEN
    CREATE ROLE solomon_auth_user_role;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'rl_auth_user_role') THEN
    CREATE ROLE rl_auth_user_role;
  END IF;

  GRANT solomon_auth_user_role TO solomon_auth_admin_role;

  GRANT USAGE ON SCHEMA auth TO solomon_auth_admin_role;
  GRANT USAGE ON SCHEMA auth TO solomon_auth_user_role;
  GRANT USAGE ON SCHEMA auth TO rl_auth_user_role;

  IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'auth_admin') THEN
    GRANT solomon_auth_admin_role TO auth_admin;
  END IF;

  IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'solomon_admin') THEN
    GRANT solomon_auth_admin_role TO solomon_admin;
    GRANT USAGE ON SCHEMA auth TO solomon_admin;
    ALTER ROLE solomon_admin BYPASSRLS;
  END IF;

  IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'solomon_user') THEN
    GRANT solomon_auth_user_role TO solomon_user;
    GRANT USAGE ON SCHEMA auth TO solomon_user;
  END IF;

  IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'rl_user') THEN
    GRANT rl_auth_user_role TO rl_user;
    GRANT USAGE ON SCHEMA auth TO rl_user;
  END IF;

  -- request-scheduler-rs reads auth.organizations and auth.api_key_replacements (both under RLS)
  -- across organizations. Must match zion's changelog-roles.sql, which also sets BYPASSRLS.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'zion_admin') THEN
    GRANT solomon_auth_user_role TO zion_admin;
    GRANT USAGE ON SCHEMA auth TO zion_admin;
    ALTER ROLE zion_admin BYPASSRLS;
  END IF;

  FOREACH v_user IN ARRAY ARRAY[
    'brawler_admin', 'brawler_user',
    'zion_user',
    'iec_admin', 'iec_user'
  ] LOOP
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = v_user) THEN
      EXECUTE format('GRANT solomon_auth_user_role TO %I', v_user);
      EXECUTE format('GRANT USAGE ON SCHEMA auth TO %I', v_user);
    END IF;
  END LOOP;

  IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'liquibase_ro') THEN
    GRANT USAGE ON SCHEMA auth TO liquibase_ro;
    GRANT USAGE ON SCHEMA public TO liquibase_ro;
    GRANT SELECT ON TABLE public.databasechangelog TO liquibase_ro;
    GRANT SELECT ON TABLE public.databasechangeloglock TO liquibase_ro;
    GRANT REFERENCES ON ALL TABLES IN SCHEMA auth TO liquibase_ro;
    ALTER DEFAULT PRIVILEGES IN SCHEMA auth GRANT REFERENCES ON TABLES TO liquibase_ro;
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'auth_admin') THEN
      ALTER DEFAULT PRIVILEGES FOR ROLE auth_admin IN SCHEMA auth GRANT REFERENCES ON TABLES TO liquibase_ro;
    END IF;
  END IF;
END
$$;
--rollback REVOKE USAGE ON SCHEMA auth FROM rl_auth_user_role, solomon_auth_user_role, solomon_auth_admin_role;
