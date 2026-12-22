#!/usr/bin/env bash
set -euo pipefail

# Manual fallback script to run Auth Liquibase migrations against Cloud SQL.
# Normal deployments run automatically via .github/workflows/deploy.yaml.

POSTGRES_USER="postgres"
LOG_LEVEL="INFO"
CONTEXT_FILTER=""
POSTGRES_PORT=""
POSTGRES_HOST=""
POSTGRES_PASSWORD=""
DATABASE_NAME=""

show_help() {
  echo "Usage: $0 -p port -h host -P password [-c context-filter] [-l log-level] [database_name|--help]"
  echo "  -p, --port port         : PostgreSQL port"
  echo "  -h, --host host         : PostgreSQL host"
  echo "  -P, --password password : PostgreSQL password"
  echo "  -c, --context-filter cf : Optional Liquibase context filter (e.g. bootstrap)"
  echo "  -l, --log-level level   : Liquibase log level (default: INFO)"
  echo "  database_name           : Database to migrate (optional; defaults to postgres_auth and postgres_auth_dev)"
  exit 0
}

while [[ $# -gt 0 ]]; do
  case $1 in
    --port|-p) POSTGRES_PORT="$2"; shift 2 ;;
    --host|-h) POSTGRES_HOST="$2"; shift 2 ;;
    --password|-P) POSTGRES_PASSWORD="$2"; shift 2 ;;
    --context-filter|-c) CONTEXT_FILTER="$2"; shift 2 ;;
    --log-level|-l) LOG_LEVEL="$2"; shift 2 ;;
    --help) show_help ;;
    -*) echo "Unknown option: $1" >&2; show_help ;;
    *)
      if [[ -z "$DATABASE_NAME" ]]; then
        DATABASE_NAME="$1"
      else
        echo "Multiple database names not supported" >&2
        show_help
      fi
      shift
      ;;
  esac
done

if [[ -z "$POSTGRES_PORT" || -z "$POSTGRES_HOST" || -z "$POSTGRES_PASSWORD" ]]; then
  echo "Error: Missing required options." >&2
  show_help
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MIGRATIONS_PATH="${SCRIPT_DIR}/../liquibase_migrations"

if [[ -z "$DATABASE_NAME" ]]; then
  databases=("postgres_auth" "postgres_auth_dev")
else
  databases=("$DATABASE_NAME")
fi

for db in "${databases[@]}"; do
  echo "Migrating database: $db"
  extra_args=()
  if [[ -n "$CONTEXT_FILTER" ]]; then
    extra_args+=(--context-filter="$CONTEXT_FILTER")
  fi
  liquibase \
    --log-level="$LOG_LEVEL" \
    --search-path="$MIGRATIONS_PATH" \
    --liquibase-schema-name=public \
    update \
    --changelog-file=changelog-master.yaml \
    --url="jdbc:postgresql://${POSTGRES_HOST}:${POSTGRES_PORT}/${db}" \
    --username="$POSTGRES_USER" \
    --password="$POSTGRES_PASSWORD" \
    "${extra_args[@]}"
done
