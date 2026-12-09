#!/bin/bash
# Create the application role/databases. Postgres superuser stays the image default ("postgres").
# Runs only on first init (empty data dir), before numbered scripts such as 90_load-dump.sh.
set -euo pipefail

: "${POSTGRES_APP_USER:?POSTGRES_APP_USER is required}"
: "${POSTGRES_APP_DB:?POSTGRES_APP_DB is required}"
POSTGRES_APP_DB_TEST="${POSTGRES_APP_DB_TEST:-${POSTGRES_APP_DB}-test}"
SUPERSET_DB="${SUPERSET_DB:-superset}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres <<EOSQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${POSTGRES_APP_USER}') THEN
    CREATE ROLE ${POSTGRES_APP_USER} LOGIN PASSWORD '${POSTGRES_APP_PASSWORD:-}';
  END IF;
END
\$\$;

SELECT 'CREATE DATABASE ${POSTGRES_APP_DB} OWNER ${POSTGRES_APP_USER}'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${POSTGRES_APP_DB}')\gexec

SELECT 'CREATE DATABASE ${POSTGRES_APP_DB_TEST} OWNER ${POSTGRES_APP_USER}'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${POSTGRES_APP_DB_TEST}')\gexec

SELECT 'CREATE DATABASE ${SUPERSET_DB} OWNER ${POSTGRES_APP_USER}'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${SUPERSET_DB}')\gexec

GRANT ALL PRIVILEGES ON DATABASE ${POSTGRES_APP_DB} TO ${POSTGRES_APP_USER};
GRANT ALL PRIVILEGES ON DATABASE ${POSTGRES_APP_DB_TEST} TO ${POSTGRES_APP_USER};
GRANT ALL PRIVILEGES ON DATABASE ${SUPERSET_DB} TO ${POSTGRES_APP_USER};
EOSQL

# PostGIS extension in app DBs (image provides the packages; extension is per-database).
for db in "$POSTGRES_APP_DB" "$POSTGRES_APP_DB_TEST"; do
  psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$db" \
    -c "CREATE EXTENSION IF NOT EXISTS postgis;"
done

echo "postgres init: role ${POSTGRES_APP_USER}, databases ${POSTGRES_APP_DB}, ${POSTGRES_APP_DB_TEST}, ${SUPERSET_DB}"
