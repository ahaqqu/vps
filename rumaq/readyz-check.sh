#!/usr/bin/env bash
# rumaq/readyz-check.sh — installed by the applier as
# /usr/local/sbin/rumaq-app-readyz-check (root:root 0755; the shell validator
# runs bash -n and shellcheck on it). The second ExecStart of
# rumaq-app-selfcheck.service: verifies the /readyz JSON body curl fetched
# against the deployed tree's migration head (shared contract: ahaqqu/RumaQ
# plan-R10 §3; handler server/src/modules/public/index.ts, head rule
# listMigrations server/src/platform/db/migrate.ts — *.sql regular files,
# LC_ALL=C / JS .sort() order, last name).
#
# Both normal deploys (ahead=false, databaseHead==artifactHead) and artifact
# rollbacks past a schema migration (ahead=true, databaseHead>artifactHead) are
# healthy as long as status=="ready", checks.database==true,
# checks.privileges==true, checks.migrations.behind==false, and
# checks.migrations.artifactHead matches the deployed tree.
set -euo pipefail

body_file="${1:?usage: rumaq-app-readyz-check <readyz-body-file>}"
migrations_dir="${RUMAQ_APP_MIGRATIONS_DIR:-/srv/rumaq-app/migrations}"

[ -f "${body_file}" ] ||
    { printf 'rumaq-app-readyz-check: no body file %s\n' "${body_file}" >&2; exit 1; }
[ -d "${migrations_dir}" ] ||
    { printf 'rumaq-app-readyz-check: missing %s\n' "${migrations_dir}" >&2; exit 1; }

head="$(find "${migrations_dir}" -maxdepth 1 -type f -name '*.sql' -printf '%f\n' | LC_ALL=C sort | tail -n 1)"
if [ -z "${head}" ]; then
    printf 'rumaq-app-readyz-check: no *.sql migrations found in %s\n' "${migrations_dir}" >&2
    exit 1
fi

actual="$(cat "${body_file}")"

fail_mismatch() {
    printf 'rumaq-app-readyz-check: /readyz body does not match the artifact\n' >&2
    printf '  expected: status=ready database=true privileges=true behind=false artifactHead=%s (ahead=false|true)\n' "${head}" >&2
    printf '  actual:   %s\n' "${actual}" >&2
    exit 1
}

s='[[:space:]]*'
re="^${s}\\{"
re+="${s}\"status\"${s}:${s}\"ready\"${s},"
re+="${s}\"checks\"${s}:${s}\\{"
re+="${s}\"database\"${s}:${s}true${s},"
re+="${s}\"privileges\"${s}:${s}true${s},"
re+="${s}\"migrations\"${s}:${s}\\{"
re+="${s}\"artifactHead\"${s}:${s}\"([^\"]+)\"${s},"
re+="${s}\"databaseHead\"${s}:${s}\"([^\"]+)\"${s},"
re+="${s}\"ahead\"${s}:${s}(false|true)${s},"
re+="${s}\"behind\"${s}:${s}false${s}"
re+="\\}${s}\\}${s}\\}${s}$"

if ! [[ "${actual}" =~ ${re} ]]; then
    fail_mismatch
fi

artifact_head="${BASH_REMATCH[1]}"
db_head="${BASH_REMATCH[2]}"
ahead="${BASH_REMATCH[3]}"

if [ "${artifact_head}" != "${head}" ]; then
    fail_mismatch
fi

if [ "${ahead}" = "false" ]; then
    [ "${db_head}" = "${head}" ] || fail_mismatch
else
    export LC_ALL=C
    [[ "${db_head}" > "${head}" ]] || fail_mismatch
fi

printf 'rumaq-app-readyz-check: /readyz matches the artifact (head %s) (ahead=%s)\n' "${head}" "${ahead}"
