#!/usr/bin/env bash
# Self-test for check_migrations.sh. psql is replaced by a stub, so no
# database is contacted.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

cat >"$tmp/psql" <<'STUB'
#!/usr/bin/env bash
query="${*: -1}"
case "$STUB_MODE" in
  unreachable) echo "psql: error: connection to $1 failed" >&2; exit 2 ;;
  unreadable) case "$query" in *"select version"*) exit 1 ;; *) echo t ;; esac ;;
  fresh) case "$query" in *to_regclass*) echo f ;; "select 1") echo 1 ;; *) exit 1 ;; esac ;;
  synced)
    case "$query" in
      *"select version"*) for f in "$STUB_DIR"/*.sql; do basename "$f" | sed -E 's/^([0-9]+)_.*/\1/'; done ;;
      *) echo t ;;
    esac ;;
esac
STUB
chmod +x "$tmp/psql"

secret="hunter2"
url="postgresql://postgres:$secret@127.0.0.1:1/postgres"

# expect <mode> <exit status> <text the output must hold> <text it must not>
expect() {
  local out rc=0
  out="$(STUB_MODE="$1" STUB_DIR="$here/migrations" DATABASE_URL="$url" \
    PATH="$tmp:$PATH" "$here/check_migrations.sh" 2>&1)" || rc=$?
  if [ "$rc" -eq "$2" ] && [[ "$out" == *"$3"* ]] && [[ "$out" != *"$4"* ]] \
    && [[ "$out" != *"$secret"* ]]; then
    echo "ok   $1"
  else
    # The output is not echoed: on a failure it may hold the connection string.
    echo "FAIL $1 (exit $rc, expected $2)"
    fail=1
  fi
}

expect unreachable 2 "could not reach the database" "DRIFT"
expect unreadable 2 "could not read" "DRIFT"
expect fresh 1 "DRIFT" "could not"
expect synced 0 "in sync" "DRIFT"

exit "$fail"
