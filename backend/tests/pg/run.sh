#!/usr/bin/env bash
# SQL regression suite against a REAL PostgreSQL (psql + a server you can create databases on).
# Usage: PGHOST=/tmp/pgt PGPORT=5544 PGUSER=postgres ./run.sh [suite-glob]   (default: all suites)
# Builds a throw-away database with the Supabase shim, applies every migration, then runs each suite.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mig="$here/../../supabase/migrations"
psql_() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }
build_db() {   # $1 = database name: Supabase shim + every migration + helpers
  local f
  psql_ -d postgres -c "create database $1"
  psql_ -d "$1" -c "do \$\$ begin if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls; end if; end \$\$"
  psql_ -d "$1" -f "$here/shim.sql"
  for f in $(ls "$mig"/*.sql | sort); do
    psql_ -d "$1" -f "$f" >/dev/null 2>"$here/.mig.err" || { echo "MIGRATION FAILED: $f"; cat "$here/.mig.err"; exit 1; }
  done
  rm -f "$here/.mig.err"
  psql_ -d "$1" -f "$here/00_helpers.sql"
}
fail=0
for f in $(ls "$here"/${1:-[1-9]*}.sql | sort); do
  db="tt_test_$$_$(basename "$f" .sql)"
  build_db "$db"
  if out=$(psql_ -d "$db" -f "$f" 2>&1); then echo "PASS  $(basename "$f")"; else echo "$out"; echo "FAIL  $(basename "$f")"; fail=1; fi
  psql_ -d postgres -c "drop database if exists $db" >/dev/null
done
exit $fail
