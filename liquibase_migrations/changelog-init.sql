--liquibase formatted sql logicalFilePath:changelog-init.sql

--changeset solomon.auth:init:1 labels:bootstrap context:bootstrap splitStatements:false
--comment: prepare auth schema, pgcrypto extension, and DB-scoped auth_admin permissions before GoTrue migrations
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'auth_admin') THEN
    GRANT auth_admin TO postgres;
    EXECUTE 'CREATE SCHEMA IF NOT EXISTS auth AUTHORIZATION auth_admin';
    EXECUTE format('GRANT CREATE ON DATABASE %I TO auth_admin', current_database());
    GRANT CREATE, USAGE ON SCHEMA public TO auth_admin;
    EXECUTE format('ALTER ROLE auth_admin IN DATABASE %I SET search_path TO auth', current_database());
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'liquibase_ro') THEN
      ALTER DEFAULT PRIVILEGES FOR ROLE auth_admin IN SCHEMA auth GRANT REFERENCES ON TABLES TO liquibase_ro;
      ALTER DEFAULT PRIVILEGES IN SCHEMA auth GRANT REFERENCES ON TABLES TO liquibase_ro;
    END IF;
  ELSE
    CREATE SCHEMA IF NOT EXISTS auth;
  END IF;
END
$$;
--rollback DROP SCHEMA IF EXISTS auth;

--changeset solomon.auth:init:2 labels:bootstrap context:bootstrap
--comment: enable pgcrypto extension required by GoTrue
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
--rollback DROP EXTENSION IF EXISTS "pgcrypto";
