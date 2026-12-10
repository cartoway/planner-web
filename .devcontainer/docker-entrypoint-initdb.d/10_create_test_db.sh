#!/bin/bash
# Devcontainer-only: create the Rails test database (not needed for prod postgres).
set -euo pipefail

: "${POSTGRES_APP_USER:?POSTGRES_APP_USER is required}"
POSTGRES_APP_DB_TEST="${POSTGRES_APP_DB_TEST:-planner-test}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v app_user="$POSTGRES_APP_USER" \
  -v app_db_test="$POSTGRES_APP_DB_TEST" <<EOSQL
CREATE DATABASE :"app_db_test" OWNER :"app_user";
EOSQL

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_APP_DB_TEST" <<EOSQL
CREATE EXTENSION hstore;
CREATE EXTENSION postgis;
EOSQL

echo "postgres init: test database ${POSTGRES_APP_DB_TEST}"
