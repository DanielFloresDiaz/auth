-- Login users for local/CI auth Postgres.
-- Mirrors Cloud SQL (solomon/.gcloud/init_cloud_sql_users.sh): creates ONLY
-- login users and passwords outside Liquibase. Schemas, extensions, non-login
-- roles, grants, BYPASSRLS, and DB-scoped search_paths live in Liquibase.

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_admin') THEN
    CREATE USER supabase_admin LOGIN CREATEROLE CREATEDB BYPASSRLS;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'auth_admin') THEN
    CREATE USER auth_admin CREATEROLE LOGIN NOREPLICATION BYPASSRLS PASSWORD 'root';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'solomon_admin') THEN
    CREATE USER solomon_admin LOGIN NOREPLICATION PASSWORD 'root';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'solomon_user') THEN
    CREATE USER solomon_user LOGIN NOREPLICATION PASSWORD 'root';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'rl_user') THEN
    CREATE USER rl_user LOGIN NOREPLICATION PASSWORD 'root';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'liquibase_ro') THEN
    CREATE USER liquibase_ro LOGIN NOREPLICATION PASSWORD 'root';
  END IF;
END
$$;
