#!/bin/bash
set -euo pipefail

# Devcontainer-only: load a compressed dump on first Postgres init.
# Dump archives are bind-mounted at /dumps. If none, web loads structure.sql + seeds.
# Marker keeps healthcheck red until this script finishes (avoids racing the dump).
DUMPS_DIR=/dumps
INIT_DONE=/var/lib/postgresql/initdb.done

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

# Exact DB name first, then first matching dump extension (Fred-style).
DUMP_FILE=""
shopt -s nullglob
for candidate in \
  "$DUMPS_DIR/${POSTGRES_APP_DB}.sql" \
  "$DUMPS_DIR/${POSTGRES_APP_DB}.gz" \
  "$DUMPS_DIR/${POSTGRES_APP_DB}.zst" \
  "$DUMPS_DIR"/*.pg_dump.gz \
  "$DUMPS_DIR"/*.gz \
  "$DUMPS_DIR"/*.zst \
  "$DUMPS_DIR"/*.sql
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

# PostGIS owns spatial_ref_sys; hand it to APP_USER so pg_restore COPY can succeed.
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_APP_DB" \
  -v app_user="$POSTGRES_APP_USER" <<EOSQL
ALTER TABLE public.spatial_ref_sys OWNER TO :"app_user";
EOSQL

FIRST_BYTES=$(decompress "$DUMP_FILE" | head -c 5 || true)

# pg_restore exits 1 on warnings (e.g. COMMENT ON EXTENSION); only fail on status > 1.
if echo "$FIRST_BYTES" | grep -q "PGDMP"; then
  echo "Detected PostgreSQL custom format, loading with pg_restore..."
  set +e
  decompress "$DUMP_FILE" | pg_restore --no-owner --no-acl \
    --username "$POSTGRES_APP_USER" --dbname "$POSTGRES_APP_DB"
  pipe_rc=("${PIPESTATUS[@]}")
  set -e
  dec_rc=${pipe_rc[0]:-0}
  rc=${pipe_rc[1]:-$dec_rc}
  if [ "$dec_rc" -ne 0 ] && [ "${#pipe_rc[@]}" -gt 1 ]; then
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
