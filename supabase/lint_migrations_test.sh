#!/usr/bin/env bash
# Self-test for lint_migrations.sh on throwaway migration files. No database.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

# A migration creating table $1, followed by any further lines given.
migration() {
  local table="$1"
  shift
  printf 'create table if not exists public.%s (\n  owner_id uuid,\n  id text,\n  primary key (owner_id, id)\n);\n' "$table"
  [ "$#" -eq 0 ] || printf '%s\n' "$@"
}

grant_both() { echo "grant select, insert on table public.$1 to authenticated, service_role;"; }

publish() { echo "do \$\$ begin execute 'alter publication powersync add table public.$1'; end \$\$;"; }

# expect pass|fail <description> <dir>. A failure must come from the same-file
# grant rule, not from some other one.
expect() {
  local out rc=pass
  out="$("$here/lint_migrations.sh" "$3" 2>&1)" || rc=fail
  if [ "$rc" = "$1" ] && { [ "$rc" = pass ] || [[ "$out" == *"in the same file"* ]]; }; then
    echo "ok   $2"
  else
    echo "FAIL $2 (expected $1)"
    echo "$out"
    fail=1
  fi
}

new_case() { mktemp -d "$tmp/XXXXXX"; }

# `dives` has a query in infra/powersync-sync-streams.yaml.
d="$(new_case)"
migration dives "$(grant_both dives)" >"$d/0031_a.sql"
expect pass "streamed table granted in the same file" "$d"

d="$(new_case)"
migration dives >"$d/0031_a.sql"
grant_both dives >"$d/0032_b.sql"
expect fail "streamed table granted only in a later file" "$d"

d="$(new_case)"
migration dives "grant select on table public.dives to authenticated;" >"$d/0031_a.sql"
expect fail "streamed table without a service_role grant" "$d"

d="$(new_case)"
migration dives "grant select on table public.dives to service_role;" \
  "revoke all on table public.dives from authenticated;" >"$d/0031_a.sql"
expect fail "streamed table without an authenticated grant" "$d"

d="$(new_case)"
migration dives "grant select on table public.dives to authenticated;" \
  "grant select on table public.dives to service_role;" >"$d/0031_a.sql"
expect pass "both grants in separate statements" "$d"

d="$(new_case)"
migration dives "-- $(grant_both dives)" >"$d/0031_a.sql"
grant_both dives >"$d/0032_b.sql"
expect fail "commented-out grant does not count" "$d"

d="$(new_case)"
migration new_thing "$(publish new_thing)" >"$d/0031_a.sql"
grant_both new_thing >"$d/0032_b.sql"
expect fail "published table not yet in the streams file" "$d"

d="$(new_case)"
migration local_only >"$d/0031_a.sql"
grant_both local_only >"$d/0032_b.sql"
expect pass "table that does not sync may be granted later" "$d"

d="$(new_case)"
migration dives >"$d/0003_a.sql"
grant_both dives >"$d/0016_b.sql"
expect pass "allow-listed old migration granted later" "$d"

expect pass "the real migrations" "$here/migrations"

exit "$fail"
