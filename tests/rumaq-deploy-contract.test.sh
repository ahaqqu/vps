#!/usr/bin/env bash
# tests/rumaq-deploy-contract.test.sh
#
# Invariant under test (vps #56): the v2 deploy contract and its fixtures are
# grammar-legal, install byte-identical through a fixture apply, and agree with
# the re-pointed units on /srv/rumaq-app. The self-check unit is installed and
# left as-is (no [Install], no service-action row); the checker compares the
# /readyz body byte-for-byte against the deployed tree's migration head. The
# dot-path mutation proves the grammar pin is not vacuous.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo
make_fake_systemctl

CONF="${REPO}/rumaq/deploy-app.conf"
UNIT="${REPO}/rumaq/systemd/rumaq-app-selfcheck.service"
GRANT="${REPO}/rumaq/sudoers/rumaq-app-deploy"

# parse_conf <file> — the shared grammar with a die stub, production flags
# (no fixture relaxation, no artifact relaxation).
parse_conf() {
    bash -c '
        die() { printf "%s\n" "$*" >&2; exit 9; }
        # shellcheck source=/dev/null
        source "'"${REPO}"'/vps/lib/vps-deploy-config.sh"
        deploy_config_parse "$1" "$1" rumaq-app 0 0
    ' parse-conf "$1"
}

# --- 1. the contract parses against the shared grammar (production paths) ----
if parse_conf "${CONF}"; then ok; else bad "rumaq/deploy-app.conf does not parse"; fi

# --- 2. the contract pins the decided reading and stays inside the grammar ---
for pin in \
    'target_dir=/srv/rumaq-app' \
    'staging_dir=/srv/rumaq-app.vps-staging' \
    'artifact=/srv/vps-incoming/rumaq-app.tar.gz' \
    'upload_user=rumaq-app-deploy' \
    'units=rumaq-web-api.service,rumaq-worker.service' \
    'health_unit=rumaq-app-selfcheck.service' \
    'health_retries=3' \
    'target_owner=rumaq-app'; do
    assert_contains "$(cat "${CONF}")" "${pin}" "the contract pins ${pin}"
done
max_bytes="$(sed -n 's/^max_bytes=//p' "${CONF}")"
if [ "${max_bytes:-0}" -ge 268435456 ]; then
    ok
else
    bad "max_bytes ${max_bytes:-} is below the 256 MiB packed-artifact cap"
fi
assert_not_contains "$(cat "${CONF}")" "health_url=" "health_unit is the health gate; health_url is absent"
assert_not_contains "$(cat "${CONF}")" "health_host=" "health_host is only valid with health_url"
assert_eq "$(grep -cE '^[^#].* ALL=\(root\) NOPASSWD:' "${GRANT}")" "1" \
    "the v2 grant names exactly one grantee"
assert_not_contains "$(cat "${GRANT}")" "NOPASSWD: ALL" "the v2 grant has no blanket line"
declared_keys="$(grep -E '^[a-z_]+=' "${CONF}" | cut -d= -f1 | sort | tr '\n' ' ')"
for key in ${declared_keys}; do
    if bash -c '. "'"${REPO}"'/vps/lib/vps-deploy-config.sh"; valid_deploy_key "${1:-}"' validate "${key}"; then
        ok
    else
        bad "the contract carries a key outside the grammar: ${key}"
    fi
done

# --- 3. a fixture apply installs all four artifacts and the three dirs --------
run_apply
assert_status 0 "the host set applies with the v2 deploy contract"
for pair in \
    "/etc/systemd/system/rumaq-app-selfcheck.service|${REPO}/rumaq/systemd/rumaq-app-selfcheck.service" \
    "/usr/local/sbin/rumaq-app-readyz-check|${REPO}/rumaq/readyz-check.sh" \
    "/etc/vps/deploy/rumaq-app.conf|${REPO}/rumaq/deploy-app.conf" \
    "/etc/sudoers.d/rumaq-app-deploy|${REPO}/rumaq/sudoers/rumaq-app-deploy"; do
    dst="${pair%%|*}"
    src="${pair#*|}"
    assert_file_eq "${ROOT}${dst}" "${src}" "${dst} is installed byte-identical"
    assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "rumaq|file|${dst}" \
        "the applied set records ${dst}"
done
for spec in '/srv/rumaq-app:755' '/srv/rumaq-app.vps-staging:700' '/etc/rumaq-app:750'; do
    dir="${spec%%:*}"
    mode="${spec##*:}"
    if [ -d "${ROOT}${dir}" ]; then ok; else bad "missing directory: ${dir}"; fi
    assert_eq "$(stat -c '%a' "${ROOT}${dir}")" "${mode}" "${dir} carries its declared mode"
done
# A fixture cannot chown, so the declared owner:group is judged from the log.
assert_contains "${LAST_OUTPUT}" "created directory: ${ROOT}/srv/rumaq-app (rumaq-app:rumaq-app 755)" \
    "the target row declares rumaq-app:rumaq-app 755"
assert_contains "${LAST_OUTPUT}" "created directory: ${ROOT}/srv/rumaq-app.vps-staging (root:root 700)" \
    "the staging row declares root:root 700"
# /etc/rumaq-app exists before the first pass (the sitting's 0750 dir carries
# the env files the activation gates), so the row converges instead of creating.
assert_contains "${LAST_OUTPUT}" "unchanged: ${ROOT}/etc/rumaq-app" \
    "the config-dir row converges with the sitting's 0750"

run_apply --dry-run
assert_status 0 "a dry-run renders the applied tree"
for dst in /etc/systemd/system/rumaq-app-selfcheck.service \
    /usr/local/sbin/rumaq-app-readyz-check \
    /etc/vps/deploy/rumaq-app.conf \
    /etc/sudoers.d/rumaq-app-deploy; do
    assert_contains "${LAST_OUTPUT}" "unchanged  ${ROOT}${dst}" "the dry-run leaves ${dst} unchanged"
done

# --- 4. the self-check unit is installed and left as-is -----------------------
installed="${ROOT}/etc/systemd/system/rumaq-app-selfcheck.service"
assert_eq "$(grep -c '^\[Install\]$' "${installed}" || true)" "0" \
    "the self-check unit has no [Install] section"
assert_eq "$(grep -c '^ExecStart=' "${installed}")" "2" "two ExecStart lines run sequentially"
assert_contains "$(cat "${installed}")" "User=rumaq-app" "the check runs as the service user"
assert_contains "$(cat "${installed}")" "http://127.0.0.1:8095/readyz" \
    "the status gate fetches the loopback readyz"
assert_contains "$(cat "${UNIT}")" "/srv/rumaq-app/migrations" \
    "the checker reads the deployed tree's migrations"
for unit in rumaq-web-api rumaq-worker rumaq-migrate; do
    assert_not_contains "$(cat "${REPO}/rumaq/systemd/${unit}.service")" "/srv/rumaq.app" \
        "${unit}.service names no dot path"
    assert_contains "$(cat "${REPO}/rumaq/systemd/${unit}.service")" "WorkingDirectory=/srv/rumaq-app" \
        "${unit}.service works in /srv/rumaq-app"
done
assert_contains "$(cat "${REPO}/rumaq/manifest")" "enable_now|rumaq-web-api.service" \
    "the activation of the web API stays"
assert_contains "$(cat "${REPO}/rumaq/manifest")" "enable_now|rumaq-worker.service" \
    "the activation of the worker stays"

# --- 5. negative control: the dot path dies at parse --------------------------
# Both target_dir and staging_dir move to the dot spelling (the staging rule
# would fire first otherwise), exactly the parse plan-R10's D1 verification ran.
mutated="${SANDBOX}/deploy-app.conf.mutated"
sed -e 's#^target_dir=/srv/rumaq-app$#target_dir=/srv/rumaq.app#' \
    -e 's#^staging_dir=/srv/rumaq-app.vps-staging$#staging_dir=/srv/rumaq.app.vps-staging#' \
    "${CONF}" >"${mutated}"
mut_status=0
mut_out="$(parse_conf "${mutated}" 2>&1)" || mut_status=$?
assert_ne "${mut_status}" "0" "the dot-path mutation dies at parse"
assert_contains "${mut_out}" "does not carry the app name" "the parser names the app-name rule"

# --- 6. the checker validates /readyz for normal deploys and rollbacks -------
migdir="${SANDBOX}/migrations"
mkdir -p "${migdir}"
printf 'older\n' >"${migdir}/20260101000000_a.sql"
head_name="20260202000000_b.sql"
printf 'newer\n' >"${migdir}/${head_name}"
expected="$(printf '{"status":"ready","checks":{"database":true,"privileges":true,"migrations":{"artifactHead":"%s","databaseHead":"%s","ahead":false,"behind":false}}}' "${head_name}" "${head_name}")"
body="${SANDBOX}/readyz.body"
printf '%s\n' "${expected}" >"${body}"
chk_out="$(RUMAQ_APP_MIGRATIONS_DIR="${migdir}" bash "${ROOT}/usr/local/sbin/rumaq-app-readyz-check" "${body}" 2>"${SANDBOX}/check.err")" || {
    bad "the checker refused the matching equal-head (ahead:false) body"
}
assert_contains "${chk_out}" "matches the artifact (head ${head_name})" "the checker proves the equal-head body"

# Rollback past a schema migration (O5 / M5): ahead=true with matching artifactHead
# and newer databaseHead must pass.
ahead_body="$(printf '{"status":"ready","checks":{"database":true,"privileges":true,"migrations":{"artifactHead":"%s","databaseHead":"20260303000000_c.sql","ahead":true,"behind":false}}}' "${head_name}")"
printf '%s\n' "${ahead_body}" >"${body}"
chk_out="$(RUMAQ_APP_MIGRATIONS_DIR="${migdir}" bash "${ROOT}/usr/local/sbin/rumaq-app-readyz-check" "${body}" 2>"${SANDBOX}/check.err")" || {
    bad "the checker refused an ahead=true rollback body"
}
assert_contains "${chk_out}" "matches the artifact (head ${head_name})" "the checker proves the ahead=true rollback body"
assert_contains "${chk_out}" "ahead=true" "the checker reports ahead=true on rollback"

# Mismatching artifactHead must fail even when status=ready and behind=false.
printf '%s\n' '{"status":"ready","checks":{"database":true,"privileges":true,"migrations":{"artifactHead":"20250101000000_old.sql","databaseHead":"20260202000000_b.sql","ahead":true,"behind":false}}}' >"${body}"
chk_status=0
RUMAQ_APP_MIGRATIONS_DIR="${migdir}" bash "${ROOT}/usr/local/sbin/rumaq-app-readyz-check" "${body}" \
    2>"${SANDBOX}/check.err" || chk_status=$?
assert_ne "${chk_status}" "0" "a mismatched artifactHead fails the check"
assert_contains "$(cat "${SANDBOX}/check.err")" "/readyz body does not match the artifact" \
    "the mismatch names the rule"
assert_contains "$(cat "${SANDBOX}/check.err")" "expected:" "the checker prints the expected contract"
assert_contains "$(cat "${SANDBOX}/check.err")" "actual:" "the checker prints the actual body"

# behind=true, status!=ready, database=false, privileges=false, and inconsistent flags must all fail.
for bad_case in \
    "behind:true|$(printf '{"status":"ready","checks":{"database":true,"privileges":true,"migrations":{"artifactHead":"%s","databaseHead":"20260101000000_a.sql","ahead":false,"behind":true}}}' "${head_name}")" \
    "status!=ready|$(printf '{"status":"unavailable","checks":{"database":true,"privileges":true,"migrations":{"artifactHead":"%s","databaseHead":"%s","ahead":false,"behind":false}}}' "${head_name}" "${head_name}")" \
    "database:false|$(printf '{"status":"ready","checks":{"database":false,"privileges":true,"migrations":{"artifactHead":"%s","databaseHead":"%s","ahead":false,"behind":false}}}' "${head_name}" "${head_name}")" \
    "privileges:false|$(printf '{"status":"ready","checks":{"database":true,"privileges":false,"migrations":{"artifactHead":"%s","databaseHead":"%s","ahead":false,"behind":false}}}' "${head_name}" "${head_name}")" \
    "ahead:true-not-newer|$(printf '{"status":"ready","checks":{"database":true,"privileges":true,"migrations":{"artifactHead":"%s","databaseHead":"%s","ahead":true,"behind":false}}}' "${head_name}" "${head_name}")" \
    "ahead:false-mismatched-dbhead|$(printf '{"status":"ready","checks":{"database":true,"privileges":true,"migrations":{"artifactHead":"%s","databaseHead":"20260303000000_c.sql","ahead":false,"behind":false}}}' "${head_name}")"; do
    case_name="${bad_case%%|*}"
    case_body="${bad_case#*|}"
    printf '%s\n' "${case_body}" >"${body}"
    chk_status=0
    RUMAQ_APP_MIGRATIONS_DIR="${migdir}" bash "${ROOT}/usr/local/sbin/rumaq-app-readyz-check" "${body}" \
        2>"${SANDBOX}/check.err" || chk_status=$?
    assert_ne "${chk_status}" "0" "readyz-check rejects ${case_name}"
done

# --- 7. a stray *.sql directory does not diverge the head ---------------------
# listMigrations counts regular *.sql files only, so the checker's head must
# ignore a *.sql directory beside the migrations: the equal body still passes,
# while a body built from the directory name fails (divergence stays a failure).
mkdir -p "${migdir}/20260303000000_c.sql"

printf '%s\n' "${expected}" >"${body}"
chk_status=0
RUMAQ_APP_MIGRATIONS_DIR="${migdir}" bash "${ROOT}/usr/local/sbin/rumaq-app-readyz-check" "${body}" \
    >"${SANDBOX}/check.out" 2>"${SANDBOX}/check.err" || chk_status=$?
assert_eq "${chk_status}" "0" "a *.sql directory does not diverge the head"
assert_contains "$(cat "${SANDBOX}/check.out")" "matches the artifact (head ${head_name})" \
    "the checker's head still names the last regular file"

printf '%s\n' '{"status":"ready","checks":{"database":true,"privileges":true,"migrations":{"artifactHead":"20260303000000_c.sql","databaseHead":"20260303000000_c.sql","ahead":false,"behind":false}}}' >"${body}"
chk_status=0
RUMAQ_APP_MIGRATIONS_DIR="${migdir}" bash "${ROOT}/usr/local/sbin/rumaq-app-readyz-check" "${body}" \
    2>"${SANDBOX}/check.err" || chk_status=$?
assert_ne "${chk_status}" "0" "a head built from the *.sql directory fails the compare"

finish
