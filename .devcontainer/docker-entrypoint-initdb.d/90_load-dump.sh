#!/bin/bash
set -euo pipefail

# Devcontainer-only: load a compressed dump on first Postgres init.
# Dump archives are bind-mounted at /dumps (see .devcontainer/docker-compose.yml).
# If none is found, leave the app DB empty — web will db:structure:load + db:seed.
# Marker file keeps healthcheck red until this script finishes (avoids racing the dump).
DUMPS_DIR="${POSTGRES_DUMPS_DIR:-/dumps}"
INIT_DONE="${POSTGRES_INIT_DONE_FILE:-/var/lib/postgresql/initdb.done}"

: "${POSTGRES_APP_USER:?POSTGRES_APP_USER is required}"
: "${POSTGRES_APP_DB:?POSTGRES_APP_DB is required}"

mark_init_done() {
  touch "$INIT_DONE"
}

app_tables_count() {
  psql -v ON_ERROR_STOP=1 -U "$POSTGRES_APP_USER" -d "$POSTGRES_APP_DB" -tAc \
    "SELECT count(*) FROM information_schema.tables
     WHERE table_schema = 'public' AND table_name IN ('customers', 'users', 'layers')"
}

# Skip only when app data is already present (PostGIS alone creates spatial_ref_sys).
if [ "$(app_tables_count)" -gt 0 ]; then
  echo "Database '$POSTGRES_APP_DB' already has app tables, skipping dump load."
  mark_init_done
  exit 0
fi

# First matching dump under /dumps (exact DB name preferred via glob order).
DUMP_FILE=""
shopt -s nullglob
for candidate in \
  "$DUMPS_DIR/${POSTGRES_APP_DB}.sql" \
  "$DUMPS_DIR/${POSTGRES_APP_DB}.pg_dump" \
  "$DUMPS_DIR/${POSTGRES_APP_DB}.pg_dump.gz" \
  "$DUMPS_DIR/${POSTGRES_APP_DB}.pg_dump.zst" \
  "$DUMPS_DIR/${POSTGRES_APP_DB}.gz" \
  "$DUMPS_DIR/${POSTGRES_APP_DB}.zst" \
  "$DUMPS_DIR"/*.pg_dump.gz \
  "$DUMPS_DIR"/*.pg_dump.zst \
  "$DUMPS_DIR"/*.pg_dump \
  "$DUMPS_DIR"/*.sql \
  "$DUMPS_DIR"/*.gz \
  "$DUMPS_DIR"/*.zst
do
  if [ -f "$candidate" ]; then
    DUMP_FILE="$candidate"
    break
  fi
done
shopt -u nullglob

if [ -z "$DUMP_FILE" ]; then
  echo "No dump in $DUMPS_DIR — web will load structure.sql + seeds on startup."
  mark_init_done
  exit 0
fi

if [ ! -r "$DUMP_FILE" ]; then
  echo "Dump exists but is not readable by $(id -un) (uid $(id -u)): $DUMP_FILE" >&2
  echo "Fix on the host: make the file readable by the container uid (e.g. chmod g+r / chown)." >&2
  exit 1
fi

decompress() {
  case "$1" in
    *.zst)
      command -v zstd >/dev/null 2>&1 || { echo "zstd command not found, cannot read $1" >&2; return 1; }
      zstd -dc "$1"
      ;;
    *.gz) gunzip -c "$1" ;;
    *) cat "$1" ;;
  esac
}

echo "Loading dump from $DUMP_FILE into database '$POSTGRES_APP_DB'..."

FIRST_BYTES=$(decompress "$DUMP_FILE" | head -c 5 || true)

# pg_restore exits 1 on warnings (e.g. COMMENT ON EXTENSION); only fail on status > 1.
# spatial_ref_sys ownership is handed to APP_USER in 00_entrypoint so COPY can succeed.
if echo "$FIRST_BYTES" | grep -q "PGDMP"; then
  echo "Detected PostgreSQL custom format, loading with pg_restore..."
  set +e
  decompress "$DUMP_FILE" | pg_restore --no-owner --no-acl \
    --username "$POSTGRES_APP_USER" --dbname "$POSTGRES_APP_DB"
  dec_rc=${PIPESTATUS[0]}
  rc=${PIPESTATUS[1]}
  set -e
  if [ "$dec_rc" -ne 0 ]; then
    echo "decompress failed with status $dec_rc" >&2
    exit "$dec_rc"
  fi
  if [ "$rc" -gt 1 ]; then
    echo "pg_restore failed with status $rc" >&2
    exit "$rc"
  fi
  if [ "$rc" -eq 1 ]; then
    echo "pg_restore finished with warnings (status 1) — continuing."
  fi
else
  echo "Detected plain SQL format, loading with psql..."
  decompress "$DUMP_FILE" | psql -v ON_ERROR_STOP=1 \
    --username "$POSTGRES_APP_USER" --dbname "$POSTGRES_APP_DB"
fi

if [ "$(app_tables_count)" -eq 0 ]; then
  echo "Dump restore finished but app tables are missing — treating as failure." >&2
  exit 1
fi

mark_init_done
echo "Dump loaded successfully!"
