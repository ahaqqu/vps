#!/usr/bin/env bash
# rumaq/readyz-check.sh — installed by the applier as
# /usr/local/sbin/rumaq-app-readyz-check (root:root 0755; the shell validator
# runs bash -n and shellcheck on it). The second ExecStart of
# rumaq-app-selfcheck.service: compares the /readyz body curl fetched against
# the exact 200 body the deployed tree must serve (shared contract: ahaqqu/
# RumaQ plan-R10 §3; handler server/src/modules/public/index.ts, head rule
# listMigrations server/src/platform/db/migrate.ts:37-46 — *.sql entries, JS
# .sort() order, last name).
#
# Wave B asserts equal heads (the health-only rehearsal's N and N+1 carry the
# same migrations). Wave E — a rollback past a real migration — revisits the
# rule (ahead=true is healthy then) with V4; see runbook/BOOTSTRAP.md §12.
set -euo pipefail

body_file="${1:?usage: rumaq-app-readyz-check <readyz-body-file>}"
migrations_dir="${RUMAQ_APP_MIGRATIONS_DIR:-/srv/rumaq-app/migrations}"

[ -f "${body_file}" ] ||
    { printf 'rumaq-app-readyz-check: no body file %s\n' "${body_file}" >&2; exit 1; }
[ -d "${migrations_dir}" ] ||
    { printf 'rumaq-app-readyz-check: missing %s\n' "${migrations_dir}" >&2; exit 1; }

head="$(find "${migrations_dir}" -maxdepth 1 -type f -name '*.sql' -printf '%f\n' | LC_ALL=C sort | tail -n 1)"
expected="$(printf '{"status":"ready","checks":{"database":true,"privileges":true,"migrations":{"artifactHead":"%s","databaseHead":"%s","ahead":false,"behind":false}}}' "${head}" "${head}")"
actual="$(cat "${body_file}")"

if [ "${actual}" != "${expected}" ]; then
    printf 'rumaq-app-readyz-check: /readyz body does not match the artifact\n' >&2
    printf '  expected: %s\n' "${expected}" >&2
    printf '  actual:   %s\n' "${actual}" >&2
    exit 1
fi
printf 'rumaq-app-readyz-check: /readyz matches the artifact (head %s)\n' "${head}"
