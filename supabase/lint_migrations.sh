#!/usr/bin/env bash
# Fails if any migration contains non-idempotent DDL. No database needed —
# a pure static check, safe to run in CI. See supabase/README.md for the
# idempotency rule every migration must follow (issue #20).
set -euo pipefail

dir="$(cd "${1:-$(dirname "${BASH_SOURCE[0]}")/migrations}" && pwd)"
[ -d "$dir" ] || { echo "migrations dir not found: $dir" >&2; exit 1; }
shopt -s nullglob
sqls=("$dir"/*.sql)
[ "${#sqls[@]}" -gt 0 ] || { echo "no migration .sql files found in $dir" >&2; exit 1; }
fail=0

for f in "${sqls[@]}"; do
  name="$(basename "$f")"

  # Rules 1–4: these statements must carry IF [NOT] EXISTS on the same line.
  while IFS=: read -r ln text; do
    [ -z "$ln" ] && continue
    echo "  $name:$ln  $(echo "$text" | sed 's/^[[:space:]]*//')"
    fail=1
  done < <(
    grep -niE 'create table |create (unique )?index |add column |drop column ' "$f" \
      | grep -viE 'if not exists|if exists' \
      | grep -vE '^[0-9]+:[[:space:]]*--' || true
  )

  # Rule 6: an `alter publication ... add table` must be guarded — only allowed
  # inside an EXECUTE string (the DO-block form). A bare ALTER is flagged.
  while IFS=: read -r ln text; do
    [ -z "$ln" ] && continue
    if ! echo "$text" | grep -qiE 'execute'; then
      echo "  $name:$ln  (unguarded) $(echo "$text" | sed 's/^[[:space:]]*//')"
      fail=1
    fi
  done < <(grep -niE '(alter|create) publication ' "$f" | grep -vE '^[0-9]+:[[:space:]]*--' || true)

  # Rule 5: every `create policy` needs a matching `drop policy if exists`.
  creates="$(grep -vE '^[[:space:]]*--' "$f" | grep -ciE 'create policy' || true)"
  drops="$(grep -vE '^[[:space:]]*--' "$f" | grep -ciE 'drop policy if exists' || true)"
  if [ "${creates:-0}" -gt "${drops:-0}" ]; then
    echo "  $name  create policy ($creates) without matching drop policy if exists ($drops)"
    fail=1
  fi
done

if [ "$fail" -ne 0 ]; then
  echo ""
  echo "FAIL: non-idempotent migration statements found (issue #20)." >&2
  exit 1
fi

# Rule 7 (cross-file): every created table needs an explicit Data API
# decision for `authenticated`, either a `grant ... to authenticated` or a
# `revoke ... from authenticated`, in some migration. Supabase no longer
# auto-grants new public tables (issue #76), so a missing grant = a table
# the app can't reach. Grant/revoke statements must be single-line.
all_sql="$(cat "${sqls[@]}" | { grep -vE '^[[:space:]]*--' || true; } | tr '[:upper:]' '[:lower:]')"
created="$(printf '%s\n' "$all_sql" \
  | sed -nE 's/^[[:space:]]*create table if not exists[[:space:]]+(public\.)?([a-z0-9_]+).*/\2/p' \
  | sort -u)"
# Object list between ` on [table] ` and ` to|from `, split on commas.
decided="$(printf '%s\n' "$all_sql" \
  | { grep -E '^[[:space:]]*(grant[[:space:]].*[[:space:]]to|revoke[[:space:]].*[[:space:]]from)[[:space:]].*authenticated' || true; } \
  | sed -E 's/.*[[:space:]]on[[:space:]]+(table[[:space:]]+)?(.*)[[:space:]]+(to|from)[[:space:]].*/\2/' \
  | tr ',' '\n' | sed -E 's/^[[:space:]]*(public\.)?//; s/[[:space:]]*$//' \
  | sort -u)"
missing="$(comm -23 <(printf '%s\n' "$created") <(printf '%s\n' "$decided"))"
if [ -n "$missing" ]; then
  echo "$missing" | sed 's/^/  no grant\/revoke to authenticated: /'
  echo ""
  echo "FAIL: tables without an explicit Data API grant (issue #76). Add e.g." >&2
  echo "  grant select, insert, update, delete on table public.<t> to authenticated, service_role;" >&2
  exit 1
fi
# A file's SQL without comments, lower case.
sql_body() {
  { grep -vE '^[[:space:]]*--' "$1" || true; } | sed -E 's/--.*$//' | tr '[:upper:]' '[:lower:]'
}

# Tables a migration body adds to the publication. Only sees single-line,
# unquoted `add table` / `for table` forms (the rule 6 convention).
published_tables() {
  {
    printf '%s\n' "$1" | sed -nE "s/.*add table[[:space:]]+([^;']*).*/\1/p" \
      | tr ',' '\n' | sed -E 's/^[[:space:]]*(public\.)?//; s/[^a-z0-9_].*$//'
    printf '%s\n' "$1" | sed -nE 's/.*create publication.*for table[[:space:]]+([^;]*).*/\1/p' \
      | tr ',' '\n' | sed -E 's/^[[:space:]]*(public\.)?//; s/[^a-z0-9_].*$//'
  } | { grep -E '.' || true; } | sort -u
}

# Rule 8 (per file, migrations numbered 0027+): a table added to the
# `powersync` publication must be created in the same file with
# `primary key (owner_id, id)`. Ids are computed from hardware and dive data,
# so two accounts can share one (0027, ARCHITECTURE.md principle 7).
fail8=0
for f in "${sqls[@]}"; do
  name="$(basename "$f")"
  num="${name%%_*}"
  case "$num" in ''|*[!0-9]*) continue ;; esac
  [ "$((10#$num))" -ge 27 ] || continue
  body="$(sql_body "$f")"
  tables="$(published_tables "$body")"
  for t in $tables; do
    # The create table block, whitespace-collapsed, up to the first line with `;`.
    block="$(printf '%s\n' "$body" | awk -v t="$t" '
      BEGIN { re = "^[ \t]*create table if not exists[ \t]+(public\\.)?" t "([ \t(]|$)" }
      $0 ~ re { on = 1 }
      on { printf "%s ", $0 }
      on && /;/ { exit }
    ' | tr -s '[:space:]' ' ')"
    if ! printf '%s' "$block" | grep -qE 'primary key ?\( ?owner_id ?, ?id ?\)'; then
      echo "  $name  synced table $t needs primary key (owner_id, id)"
      fail8=1
    fi
  done
done
if [ "$fail8" -ne 0 ]; then
  echo ""
  echo "FAIL: synced tables must use primary key (owner_id, id) (ARCHITECTURE.md principle 7)." >&2
  exit 1
fi
# Rule 9 (per file): the migration that creates a synced table grants it to
# `authenticated` and `service_role` itself. Rule 7 is satisfied by a later
# file, which leaves every upload failing until that one is deployed too.
# Synced = queried in the Sync Streams file, or published by this migration.
streams="$(dirname "${BASH_SOURCE[0]}")/../infra/powersync-sync-streams.yaml"
[ -f "$streams" ] || { echo "sync streams file not found: $streams" >&2; exit 1; }
streamed="$(sed -nE 's/^[[:space:]]*- SELECT \* FROM ([a-z0-9_]+) .*/\1/p' "$streams" | sort -u)"
[ -n "$streamed" ] || { echo "no synced tables found in $streams" >&2; exit 1; }
# These created their tables before the rule; 0016 grants them all. Deployed
# migrations are never rewritten, so do not add new numbers here.
granted_later=" 0001 0003 0004 0011 0013 0014 "
fail9=0
for f in "${sqls[@]}"; do
  name="$(basename "$f")"
  [[ "$granted_later" == *" ${name%%_*} "* ]] && continue
  body="$(sql_body "$f")"
  synced="$(printf '%s\n%s\n' "$streamed" "$(published_tables "$body")" | sort -u)"
  created="$(printf '%s\n' "$body" \
    | sed -nE 's/^[[:space:]]*create table if not exists[[:space:]]+(public\.)?([a-z0-9_]+).*/\2/p' \
    | sort -u)"
  for t in $(comm -12 <(printf '%s\n' "$created") <(printf '%s\n' "$synced")); do
    for role in authenticated service_role; do
      if ! printf '%s\n' "$body" | grep -qE \
        "^[[:space:]]*grant[[:space:]].*[[:space:]]on[[:space:]]+(table[[:space:]]+)?([a-z0-9_. ]+,[[:space:]]*)*(public\.)?$t([[:space:]]*,[[:space:]]*[a-z0-9_.]+)*[[:space:]]+to[[:space:]].*$role"; then
        echo "  $name  synced table $t needs a grant to $role in the same file"
        fail9=1
      fi
    done
  done
done
if [ "$fail9" -ne 0 ]; then
  echo ""
  echo "FAIL: a synced table is granted in the migration that creates it (ARCHITECTURE.md principle 7)." >&2
  exit 1
fi
echo "OK: all migrations are idempotent and every table has explicit Data API grants."
