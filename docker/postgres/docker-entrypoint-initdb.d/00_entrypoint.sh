#!/bin/bash
# Create the application role/databases. Postgres superuser stays the image default ("postgres").
# Runs only on first init (empty data dir). Devcontainer may run additional scripts after this.
set -euo pipefail

: "${POSTGRES_APP_USER:?POSTGRES_APP_USER is required}"
: "${POSTGRES_APP_DB:?POSTGRES_APP_DB is required}"
POSTGRES_APP_DB_TEST="${POSTGRES_APP_DB_TEST:-${POSTGRES_APP_DB}-test}"
SUPERSET_DB="${SUPERSET_DB:-superset}"

# psql -v :'var' / :"var" quote literals and identifiers (handles planner-test, passwords with ').
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v app_user="$POSTGRES_APP_USER" \
  -v app_password="${POSTGRES_APP_PASSWORD:-}" \
  -v app_db="$POSTGRES_APP_DB" \
  -v app_db_test="$POSTGRES_APP_DB_TEST" \
  -v superset_db="$SUPERSET_DB" <<EOSQL
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'app_user', :'app_password')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'app_user')\gexec

SELECT format('CREATE DATABASE %I OWNER %I', :'app_db', :'app_user')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'app_db')\gexec

SELECT format('CREATE DATABASE %I OWNER %I', :'app_db_test', :'app_user')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'app_db_test')\gexec

SELECT format('CREATE DATABASE %I OWNER %I', :'superset_db', :'app_user')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'superset_db')\gexec

SELECT format('GRANT ALL PRIVILEGES ON DATABASE %I TO %I', :'app_db', :'app_user')\gexec
SELECT format('GRANT ALL PRIVILEGES ON DATABASE %I TO %I', :'app_db_test', :'app_user')\gexec
SELECT format('GRANT ALL PRIVILEGES ON DATABASE %I TO %I', :'superset_db', :'app_user')\gexec
EOSQL

# Extensions must be created as superuser. Hand spatial_ref_sys to the app role so dump
# restores and structure.sql loads as APP_USER do not hit "permission denied".
# COMMENT ON EXTENSION is omitted from structure.sql (ALTER EXTENSION OWNER unsupported here).
for db in "$POSTGRES_APP_DB" "$POSTGRES_APP_DB_TEST"; do
  psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$db" \
    -v app_user="$POSTGRES_APP_USER" <<EOSQL
CREATE EXTENSION IF NOT EXISTS hstore;
CREATE EXTENSION IF NOT EXISTS postgis;
SELECT format('ALTER TABLE IF EXISTS public.spatial_ref_sys OWNER TO %I', :'app_user')\gexec
EOSQL
done

echo "postgres init: role ${POSTGRES_APP_USER}, databases ${POSTGRES_APP_DB}, ${POSTGRES_APP_DB_TEST}, ${SUPERSET_DB}"
