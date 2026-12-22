#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "/init_users.sql" ]; then
  USERS_SQL="/init_users.sql"
else
  USERS_SQL="${SCRIPT_DIR}/hack/init_users.sql"
fi

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" -f "$USERS_SQL"
