#!/usr/bin/env bash
# Devcontainer web entrypoint: structure/seeds if empty, else migrate; Puma on 8080, optional VRT.
set -euo pipefail

cd /srv/app

# Rails 6.1 db:prepare on an already-created empty DB runs migrate, not structure.sql.
# Dump path: app tables exist → migrate only. No dump: load structure.sql then seed.
echo "==> Preparing database"
set +e
bundle exec rails runner 'exit(ActiveRecord::Base.connection.table_exists?(:customers) ? 0 : 2)'
rc=$?
set -e
case "$rc" in
  0)
    echo "==> App schema present - running db:migrate"
    bundle exec rake db:migrate
    ;;
  2)
    echo "==> Empty DB (no dump) - loading db:structure:load + db:seed"
    bundle exec rake db:structure:load
    bundle exec rake db:seed
    ;;
  *)
    echo "==> Failed to inspect database schema (exit $rc)" >&2
    exit "$rc"
    ;;
esac

if [[ "${LOOKBOOK_VRT:-0}" == "1" ]]; then
  echo "==> Preparing Lookbook VRT (Rails test on :3001)"
  (
    export RAILS_ENV=test
    export DATABASE_URL="postgres://${POSTGRES_APP_USER:-planner}:${POSTGRES_APP_PASSWORD}@db:5432/${POSTGRES_APP_DB_TEST:-planner-test}"
    NODE_ENV=test bundle exec rails webpacker:compile
    bundle exec rails db:test:prepare
    exec bundle exec rails server -e test -p 3001 -b 0.0.0.0
  ) &
fi

echo "==> Starting Puma on :8080"
exec bundle exec puma -v -p 8080 --pidfile server.pid -t "${PUMA_WORKERS:-0:4}"
