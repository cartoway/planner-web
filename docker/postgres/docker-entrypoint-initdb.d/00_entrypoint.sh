#!/bin/bash
# Create the application role/databases. Postgres superuser stays the image default ("postgres").
# Runs only on first init (empty data dir). Devcontainer may run additional scripts after this.
set -euo pipefail

: "${POSTGRES_APP_USER:?POSTGRES_APP_USER is required}"
: "${POSTGRES_APP_DB:?POSTGRES_APP_DB is required}"
SUPERSET_DB="${SUPERSET_DB:-superset}"

# :"var" / :'var' quote identifiers and literals (hyphens, passwords with ').
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v app_user="$POSTGRES_APP_USER" \
  -v app_password="${POSTGRES_APP_PASSWORD:-}" \
  -v app_db="$POSTGRES_APP_DB" \
  -v superset_db="$SUPERSET_DB" <<EOSQL
CREATE ROLE :"app_user" LOGIN PASSWORD :'app_password';
CREATE DATABASE :"app_db" OWNER :"app_user";
CREATE DATABASE :"superset_db" OWNER :"app_user";
EOSQL

# Extensions must be created as superuser (app role cannot CREATE EXTENSION).
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_APP_DB" <<EOSQL
CREATE EXTENSION IF NOT EXISTS hstore;
CREATE EXTENSION IF NOT EXISTS postgis;
EOSQL

echo "postgres init: role ${POSTGRES_APP_USER}, databases ${POSTGRES_APP_DB}, ${SUPERSET_DB}"
