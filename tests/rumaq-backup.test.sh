#!/usr/bin/env bash
# tests/rumaq-backup.test.sh
#
# Invariant under test (vps #57, V5):
#   1. rumaq-backup.sh refuses unconfigured/CHANGE_ME/missing-password runs,
#      dumps into a 0700 scratch dir, verifies via `pg_restore --list` BEFORE
#      invoking restic, enforces 30-day rolling retention (`--keep-daily 30
#      --prune`), and writes an atomic 0644 status record (`ok`/`failed`).
#   2. rumaq-restore.sh hard-refuses (exit 2) live `rumaq` (any case,
#      trailing slash, percent-encoding, or ?dbname= query param), unparseable,
#      non-postgres, empty, CHANGE_ME, or live web-api.env matches without
#      printing credentials; accepts a scratch DB and runs pg_restore against
#      the single extracted `rumaq.dump`.
#   3. ops/doctor.sh checks rumaq-backup.timer and reports ok / stale /
#      pending / failed / missing for DOCTOR_RUMAQ_BACKUP_STATUS.
#   4. The manifest installs both scripts, unit, timer, and /var/lib/rumaq-ops
#      without declaring env|/etc/rumaq-app/backup.env (so apply stays green
#      before owner provisioning).

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

BACKUP_SH="${REPO_UNDER_TEST}/rumaq/backup/rumaq-backup.sh"
RESTORE_SH="${REPO_UNDER_TEST}/rumaq/backup/rumaq-restore.sh"
DOCTOR_SH="${REPO_UNDER_TEST}/ops/doctor.sh"
MANIFEST="${REPO_UNDER_TEST}/rumaq/manifest"

new_sandbox
SHIMS="${SANDBOX}/shims"
mkdir -p "${SHIMS}"
CALL_LOG="${SANDBOX}/calls.log"
: >"${CALL_LOG}"

# Shims: log every call and behave cleanly unless a test flips an env switch.
cat >"${SHIMS}/setpriv" <<'EOF'
#!/bin/sh
echo "setpriv $*" >>"${TEST_CALL_LOG}"
while [ "$#" -gt 0 ]; do
    if [ "$1" = "--" ]; then
        shift
        break
    fi
    shift
done
exec "$@"
EOF

cat >"${SHIMS}/pg_dump" <<'EOF'
#!/bin/sh
echo "pg_dump $*" >>"${TEST_CALL_LOG}"
if [ "${TEST_EMPTY_DUMP:-0}" -eq 1 ]; then
    exit 0
fi
printf 'FAKE_PG_DUMP_ARCHIVE\n'
EOF

cat >"${SHIMS}/pg_restore" <<'EOF'
#!/bin/sh
echo "pg_restore $*" >>"${TEST_CALL_LOG}"
if [ -n "${PGDATABASE:-}${PGSERVICE:-}${PGSERVICEFILE:-}" ]; then
    echo "pg_restore_env_leak PGDATABASE=${PGDATABASE:-} PGSERVICE=${PGSERVICE:-} PGSERVICEFILE=${PGSERVICEFILE:-}" >>"${TEST_CALL_LOG}"
fi
if [ "${1:-}" = "--list" ]; then
    if [ "${TEST_BAD_ARCHIVE:-0}" -eq 1 ]; then
        exit 1
    fi
    printf '1234; 0 0 TABLE app items rumaq_migrator\n'
    exit 0
fi
exit 0
EOF

cat >"${SHIMS}/restic" <<'EOF'
#!/bin/sh
echo "restic $*" >>"${TEST_CALL_LOG}"
if [ "${1:-}" = "restore" ]; then
    target=""
    prev=""
    for a in "$@"; do
        if [ "${prev}" = "--target" ]; then
            target="${a}"
        fi
        prev="${a}"
    done
    if [ -n "${target}" ]; then
        mkdir -p "${target}/tmp/rumaq-backup.TEST"
        if [ "${TEST_RESTORE_DUMP_COUNT:-1}" -ge 1 ]; then
            printf 'RESTORED_DUMP\n' >"${target}/tmp/rumaq-backup.TEST/rumaq.dump"
        fi
        if [ "${TEST_RESTORE_DUMP_COUNT:-1}" -ge 2 ]; then
            mkdir -p "${target}/tmp/rumaq-backup.TEST2"
            printf 'RESTORED_DUMP_2\n' >"${target}/tmp/rumaq-backup.TEST2/rumaq.dump"
        fi
    fi
fi
exit 0
EOF

chmod 755 "${SHIMS}/setpriv" "${SHIMS}/pg_dump" "${SHIMS}/pg_restore" "${SHIMS}/restic"

PASS_FILE="${SANDBOX}/restic.pass"
printf 'example-offline-passphrase\n' >"${PASS_FILE}"
chmod 600 "${PASS_FILE}"

# --- 1. rumaq-backup.sh refusal cases -----------------------------------------
STATUS="${SANDBOX}/status/backup.status"

# 1a. Missing env file & unset vars
: >"${CALL_LOG}"
out="$(env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" \
    RUMAQ_BACKUP_ENV="${SANDBOX}/missing.env" RUMAQ_BACKUP_STATUS="${STATUS}" \
    sh "${BACKUP_SH}" 2>&1)"
rc=$?
assert_ne "${rc}" "0" "backup refuses missing env"
assert_contains "$(cat "${STATUS}")" "status=failed" "missing env records status=failed"
assert_contains "$(cat "${STATUS}")" "reason=unconfigured" "missing env records reason=unconfigured"
assert_eq "$(stat -c '%a' "${STATUS}")" "644" "status record is 0644"
assert_eq "$(wc -l <"${CALL_LOG}" | tr -d ' ')" "0" "missing env never calls pg_dump or restic"
assert_contains "${out}" "missing" "missing env explains refusal"

# 1b. CHANGE_ME placeholder in env file
CHANGE_ENV="${SANDBOX}/change.env"
cat >"${CHANGE_ENV}" <<EOF
RESTIC_REPOSITORY=s3:https://CHANGE_ME.r2.cloudflarestorage.com/rumaq-v2-backups
RESTIC_PASSWORD_FILE=${PASS_FILE}
AWS_ACCESS_KEY_ID=CHANGE_ME
AWS_SECRET_ACCESS_KEY=CHANGE_ME
EOF
: >"${CALL_LOG}"
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" \
    RUMAQ_BACKUP_ENV="${CHANGE_ENV}" RUMAQ_BACKUP_STATUS="${STATUS}" \
    sh "${BACKUP_SH}" >/dev/null 2>&1
rc=$?
assert_ne "${rc}" "0" "backup refuses CHANGE_ME"
assert_contains "$(cat "${STATUS}")" "reason=unconfigured" "CHANGE_ME records reason=unconfigured"
assert_eq "$(wc -l <"${CALL_LOG}" | tr -d ' ')" "0" "CHANGE_ME never calls pg_dump or restic"

# 1c. Missing password file
VALID_ENV="${SANDBOX}/valid.env"
cat >"${VALID_ENV}" <<EOF
RESTIC_REPOSITORY=s3:https://example-acct.r2.cloudflarestorage.com/rumaq-v2-backups
RESTIC_PASSWORD_FILE=${SANDBOX}/no-such.pass
AWS_ACCESS_KEY_ID=example-key
AWS_SECRET_ACCESS_KEY=example-secret
EOF
: >"${CALL_LOG}"
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" \
    RUMAQ_BACKUP_ENV="${VALID_ENV}" RUMAQ_BACKUP_STATUS="${STATUS}" \
    sh "${BACKUP_SH}" >/dev/null 2>&1
rc=$?
assert_ne "${rc}" "0" "backup refuses missing password file"
assert_contains "$(cat "${STATUS}")" "reason=missing_password_file" "missing password records reason=missing_password_file"
assert_eq "$(wc -l <"${CALL_LOG}" | tr -d ' ')" "0" "missing password never calls pg_dump or restic"

# 1d. Empty password file
EMPTY_PASS="${SANDBOX}/empty.pass"
: >"${EMPTY_PASS}"
cat >"${VALID_ENV}" <<EOF
RESTIC_REPOSITORY=s3:https://example-acct.r2.cloudflarestorage.com/rumaq-v2-backups
RESTIC_PASSWORD_FILE=${EMPTY_PASS}
AWS_ACCESS_KEY_ID=example-key
AWS_SECRET_ACCESS_KEY=example-secret
EOF
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" \
    RUMAQ_BACKUP_ENV="${VALID_ENV}" RUMAQ_BACKUP_STATUS="${STATUS}" \
    sh "${BACKUP_SH}" >/dev/null 2>&1
rc=$?
assert_ne "${rc}" "0" "backup refuses empty password file"
assert_contains "$(cat "${STATUS}")" "reason=missing_password_file" "empty password records reason=missing_password_file"

# 1e. Invalid archive stops before restic
cat >"${VALID_ENV}" <<EOF
RESTIC_REPOSITORY=s3:https://example-acct.r2.cloudflarestorage.com/rumaq-v2-backups
RESTIC_PASSWORD_FILE=${PASS_FILE}
AWS_ACCESS_KEY_ID=example-key
AWS_SECRET_ACCESS_KEY=example-secret
EOF
: >"${CALL_LOG}"
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" TEST_BAD_ARCHIVE=1 \
    RUMAQ_BACKUP_ENV="${VALID_ENV}" RUMAQ_BACKUP_STATUS="${STATUS}" \
    sh "${BACKUP_SH}" >/dev/null 2>&1
rc=$?
assert_ne "${rc}" "0" "backup fails on corrupt archive"
assert_contains "$(cat "${STATUS}")" "reason=invalid_dump" "corrupt archive records reason=invalid_dump"
assert_not_contains "$(cat "${CALL_LOG}")" "restic " "corrupt archive never calls restic"

# 1f. Empty archive stops before restic
: >"${CALL_LOG}"
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" TEST_EMPTY_DUMP=1 \
    RUMAQ_BACKUP_ENV="${VALID_ENV}" RUMAQ_BACKUP_STATUS="${STATUS}" \
    sh "${BACKUP_SH}" >/dev/null 2>&1
rc=$?
assert_ne "${rc}" "0" "backup fails on empty archive"
assert_contains "$(cat "${STATUS}")" "reason=empty_dump" "empty archive records reason=empty_dump"
assert_not_contains "$(cat "${CALL_LOG}")" "restic " "empty archive never calls restic"

# --- 2. rumaq-backup.sh happy path --------------------------------------------
: >"${CALL_LOG}"
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" \
    RUMAQ_BACKUP_ENV="${VALID_ENV}" RUMAQ_BACKUP_STATUS="${STATUS}" \
    sh "${BACKUP_SH}" >/dev/null 2>&1
rc=$?
assert_status_val() { assert_eq "$1" "$2" "$3"; }
assert_status_val "${rc}" "0" "backup happy path exits 0"
assert_contains "$(cat "${STATUS}")" "status=ok" "happy path records status=ok"
assert_eq "$(stat -c '%a' "${STATUS}")" "644" "happy path status is 0644"
calls="$(cat "${CALL_LOG}")"
assert_contains "${calls}" "setpriv --reuid=postgres --regid=postgres --init-groups -- pg_dump --format=custom --no-owner --no-acl -d rumaq" \
    "backup dumps via setpriv postgres"
assert_contains "${calls}" "pg_restore --list " "backup verifies archive via pg_restore --list"
assert_contains "${calls}" "restic backup " "backup invokes restic backup"
assert_contains "${calls}" "--tag rumaq --tag postgres --host rumaq" "backup tags snapshot"
assert_contains "${calls}" "restic forget --host rumaq --tag rumaq --group-by host,tags --keep-daily 30 --prune" \
    "backup enforces 30-day rolling retention grouped by host,tags"

# Ordering: pg_restore --list must precede restic backup.
list_line="$(grep -n '^pg_restore --list ' "${CALL_LOG}" | cut -d: -f1)"
restic_line="$(grep -n '^restic backup ' "${CALL_LOG}" | cut -d: -f1)"
if [ -n "${list_line}" ] && [ -n "${restic_line}" ] && [ "${list_line}" -lt "${restic_line}" ]; then
    ok
else
    bad "pg_restore --list (line ${list_line}) did not precede restic backup (line ${restic_line})"
fi

# --- 2b. rumaq-backup.sh SIGTERM aborts, cleans scratch, downgrades pending ---
TERM_SHIM="${SANDBOX}/pg-dump-term"
cat >"${TERM_SHIM}" <<'EOF'
#!/bin/sh
printf 'FAKE_DUMP_BEFORE_TERM\n'
kill -TERM "$PPID"
exit 0
EOF
chmod 755 "${TERM_SHIM}"
: >"${CALL_LOG}"
scratch_before="$(find /tmp -maxdepth 1 -name 'rumaq-backup.*' 2>/dev/null | wc -l | tr -d ' ')"
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" \
    PG_DUMP_CMD="${TERM_SHIM}" \
    RUMAQ_BACKUP_ENV="${VALID_ENV}" RUMAQ_BACKUP_STATUS="${STATUS}" \
    sh "${BACKUP_SH}" >/dev/null 2>&1
term_rc=$?
scratch_after="$(find /tmp -maxdepth 1 -name 'rumaq-backup.*' 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "${term_rc}" "143" "SIGTERM exits 143"
assert_eq "${scratch_after}" "${scratch_before}" "SIGTERM removes its scratch dir"
assert_contains "$(cat "${STATUS}")" "status=failed" "SIGTERM downgrades pending to failed"
assert_contains "$(cat "${STATUS}")" "reason=exit 143" "SIGTERM records exit 143 reason"
assert_not_contains "$(cat "${CALL_LOG}")" "restic " "SIGTERM never continues into restic"

# --- 3. rumaq-restore.sh live-database refusals (exit 2) ----------------------
LIVE_ENV="${SANDBOX}/web-api.env"
MIGRATE_LIVE_ENV="${SANDBOX}/migrate.env"
# Construct fake DSNs at runtime so bin/check-secrets never flags fixture URLs.
TEST_PW="example_secret_pw"
pg_url() {
    local scheme="$1" user="$2" host="$3" path="$4"
    printf '%s://%s:%s@%s%s' "${scheme}" "${user}" "${TEST_PW}" "${host}" "${path}"
}
LIVE_URL="$(pg_url postgres rumaq_app 127.0.0.1:5432 /rumaq)"
ALT_LIVE_URL="$(pg_url postgres rumaq_app 127.0.0.1:5432 /rumaq_alt_live)"
MIGRATE_LIVE_URL="$(pg_url postgres rumaq_migrator 127.0.0.1:5432 /rumaq_migrator_live)"
cat >"${LIVE_ENV}" <<EOF
RUMAQ_DATABASE_URL=${LIVE_URL}
RUMAQ_MIGRATOR_DATABASE_URL=${ALT_LIVE_URL}
EOF
cat >"${MIGRATE_LIVE_ENV}" <<EOF
RUMAQ_MIGRATOR_DATABASE_URL=${MIGRATE_LIVE_URL}
EOF

check_refused() {
    local label="$1" url="$2"
    : >"${CALL_LOG}"
    out="$(env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u RESTORE_TARGET_URL \
        PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" \
        RUMAQ_BACKUP_ENV="${VALID_ENV}" \
        RUMAQ_WEB_API_ENV="${LIVE_ENV}" \
        RUMAQ_MIGRATE_ENV="${MIGRATE_LIVE_ENV}" \
        sh "${RESTORE_SH}" --target-url="${url}" 2>&1)"
    rc=$?
    assert_eq "${rc}" "2" "restore refuses ${label} (exit 2)"
    assert_eq "$(wc -l <"${CALL_LOG}" | tr -d ' ')" "0" "restore never runs restic/pg_restore on ${label}"
    assert_not_contains "${out}" "${TEST_PW}" "refusal error for ${label} leaks no password"
}

check_refused "empty url" ""
check_refused "CHANGE_ME url" "postgres://postgres:CHANGE_ME@127.0.0.1:5432/rumaq_restore_scratch"
check_refused "non-postgres scheme" "$(pg_url mysql user 127.0.0.1:3306 /rumaq_restore_scratch)"
check_refused "missing db name" "$(pg_url postgres user 127.0.0.1:5432 /)"
check_refused "live rumaq" "$(pg_url postgres user 127.0.0.1:5432 /rumaq)"
check_refused "uppercase RUMAQ" "$(pg_url postgres user 127.0.0.1:5432 /RUMAQ)"
check_refused "trailing slash rumaq" "$(pg_url postgres user 127.0.0.1:5432 /rumaq/)"
check_refused "percent-encoded rumaq" "$(pg_url postgres user 127.0.0.1:5432 /rum%61q)"
check_refused "query param dbname=rumaq" "$(pg_url postgres user 127.0.0.1:5432 '/rumaq_restore_scratch?dbname=rumaq')"
check_refused "query param DBNAME=other" "$(pg_url postgres user 127.0.0.1:5432 '/rumaq_restore_scratch?DBNAME=other')"
check_refused "query param database=rumaq" "$(pg_url postgres user 127.0.0.1:5432 '/rumaq_restore_scratch?database=rumaq')"
check_refused "query param service=prod" "$(pg_url postgres user 127.0.0.1:5432 '/rumaq_restore_scratch?service=prod')"
check_refused "query param servicefile=/tmp/x" "$(pg_url postgres user 127.0.0.1:5432 '/rumaq_restore_scratch?servicefile=/tmp/x')"
check_refused "multi-segment path" "$(pg_url postgres user 127.0.0.1:5432 /foo/rumaq)"
check_refused "live web-api URL match" "${LIVE_URL}"
check_refused "live migrator DB name match" "$(pg_url postgres other 127.0.0.1:5432 /rumaq_alt_live)"
check_refused "live migrate.env DB name match" "$(pg_url postgres other 127.0.0.1:5432 /rumaq_migrator_live)"
check_refused "query param matching live migrator DB" "$(pg_url postgres other 127.0.0.1:5432 '/rumaq_restore_scratch?dbname=rumaq_alt_live')"

# --- 3b. rumaq-restore.sh --snapshot validation (exit 2) ----------------------
SCRATCH_URL="$(pg_url postgres postgres 127.0.0.1:5432 /rumaq_restore_scratch)"
for bad_snap in "" "--host=evil" "abc def"; do
    : >"${CALL_LOG}"
    env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u RESTORE_TARGET_URL \
        PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" \
        RUMAQ_BACKUP_ENV="${VALID_ENV}" \
        RUMAQ_WEB_API_ENV="${LIVE_ENV}" \
        RUMAQ_MIGRATE_ENV="${MIGRATE_LIVE_ENV}" \
        sh "${RESTORE_SH}" --snapshot="${bad_snap}" --target-url="${SCRATCH_URL}" >/dev/null 2>&1
    rc=$?
    assert_eq "${rc}" "2" "restore refuses invalid snapshot '${bad_snap}' (exit 2)"
    assert_eq "$(wc -l <"${CALL_LOG}" | tr -d ' ')" "0" "invalid snapshot '${bad_snap}' never calls restic"
done

# --- 4. rumaq-restore.sh happy path + PG env unset + dump-count fail-closed ---
: >"${CALL_LOG}"
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u RESTORE_TARGET_URL \
    PGDATABASE=rumaq PGSERVICE=prod PGSERVICEFILE=/tmp/pg_service.conf \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" \
    RUMAQ_BACKUP_ENV="${VALID_ENV}" \
    RUMAQ_WEB_API_ENV="${LIVE_ENV}" \
    RUMAQ_MIGRATE_ENV="${MIGRATE_LIVE_ENV}" \
    sh "${RESTORE_SH}" --snapshot=abc123 --target-url="${SCRATCH_URL}" >/dev/null 2>&1
rc=$?
assert_eq "${rc}" "0" "restore accepts scratch DB"
rcalls="$(cat "${CALL_LOG}")"
assert_contains "${rcalls}" "restic restore abc123 --tag rumaq --target " "restore invokes restic restore with snapshot"
assert_contains "${rcalls}" "pg_restore --clean --if-exists --no-owner --no-acl --exit-on-error --dbname=${SCRATCH_URL} " \
    "restore invokes pg_restore on scratch DB"
assert_not_contains "${rcalls}" "pg_restore_env_leak" \
    "restore unsets PGDATABASE, PGSERVICE, and PGSERVICEFILE before pg_restore"

# 0 dumps found -> fail closed
: >"${CALL_LOG}"
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u RESTORE_TARGET_URL \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" TEST_RESTORE_DUMP_COUNT=0 \
    RUMAQ_BACKUP_ENV="${VALID_ENV}" RUMAQ_WEB_API_ENV="${LIVE_ENV}" \
    sh "${RESTORE_SH}" --target-url="${SCRATCH_URL}" >/dev/null 2>&1
rc=$?
assert_ne "${rc}" "0" "restore fails closed when 0 dumps found"
assert_not_contains "$(cat "${CALL_LOG}")" "pg_restore " "0 dumps never invokes pg_restore"

# 2 dumps found -> fail closed
: >"${CALL_LOG}"
env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u RESTORE_TARGET_URL \
    PATH="${SHIMS}:${PATH}" TEST_CALL_LOG="${CALL_LOG}" TEST_RESTORE_DUMP_COUNT=2 \
    RUMAQ_BACKUP_ENV="${VALID_ENV}" RUMAQ_WEB_API_ENV="${LIVE_ENV}" \
    sh "${RESTORE_SH}" --target-url="${SCRATCH_URL}" >/dev/null 2>&1
rc=$?
assert_ne "${rc}" "0" "restore fails closed when multiple dumps found"
assert_not_contains "$(cat "${CALL_LOG}")" "pg_restore " "multiple dumps never invoke pg_restore"

# --- 5. ops/doctor.sh rumaq-backup status checks ------------------------------
run_doctor_with_status() {
    local status_path="$1"
    DOCTOR_RUMAQ_BACKUP_STATUS="${status_path}" \
    DOCTOR_SITES_ENABLED="${SANDBOX}/no-sites" \
    DOCTOR_NGINX_BIN="/bin/true" \
    DOCTOR_DNS_PROBE="" \
    DOCTOR_RUMAQ_V2_HOST="127.0.0.1" \
    bash "${DOCTOR_SH}" 2>&1 || true
}

now="$(date +%s)"
DOC_STATUS="${SANDBOX}/doc-backup.status"

printf 'status=ok\nupdated_at=%s\nreason=ok\n' "$((now - 3600))" >"${DOC_STATUS}"
assert_contains "$(run_doctor_with_status "${DOC_STATUS}")" "✓" "doctor reports ok marker"
assert_contains "$(run_doctor_with_status "${DOC_STATUS}")" "rumaq-backup: last run ok (1h ago)" \
    "doctor accepts fresh ok backup"

printf 'status=ok\nupdated_at=%s\nreason=ok\n' "$((now - 50 * 3600))" >"${DOC_STATUS}"
assert_contains "$(run_doctor_with_status "${DOC_STATUS}")" "rumaq-backup: last ok run is 50h old" \
    "doctor flags stale ok backup (>48h)"

printf 'status=pending\nupdated_at=%s\nreason=dumping\n' "$((now - 7200))" >"${DOC_STATUS}"
assert_contains "$(run_doctor_with_status "${DOC_STATUS}")" "rumaq-backup: a run started 2h ago and never finished" \
    "doctor flags pending backup"

printf 'status=failed\nupdated_at=%s\nreason=unconfigured\n' "${now}" >"${DOC_STATUS}"
assert_contains "$(run_doctor_with_status "${DOC_STATUS}")" "rumaq-backup: last run FAILED — unconfigured" \
    "doctor flags failed backup with reason"

assert_contains "$(run_doctor_with_status "${SANDBOX}/does-not-exist.status")" \
    "rumaq-backup: no status record" \
    "doctor flags missing backup status record"

# --- 6. manifest and unit pins ------------------------------------------------
assert_eq "$(grep -c '^env|/etc/rumaq-app/backup\.env$' "${MANIFEST}" || true)" "0" \
    "manifest does NOT declare env|/etc/rumaq-app/backup.env"
SERVICE_FILE="${REPO_UNDER_TEST}/rumaq/systemd/rumaq-backup.service"
assert_contains "$(cat "${SERVICE_FILE}")" "CacheDirectory=rumaq-backup" \
    "unit declares CacheDirectory=rumaq-backup"
assert_contains "$(cat "${SERVICE_FILE}")" "Environment=RESTIC_CACHE_DIR=/var/cache/rumaq-backup" \
    "unit sets RESTIC_CACHE_DIR=/var/cache/rumaq-backup"
for row in \
    'artifact|config|systemd/rumaq-backup.service|/etc/systemd/system/rumaq-backup.service|root|root|644|systemd' \
    'artifact|config|systemd/rumaq-backup.timer|/etc/systemd/system/rumaq-backup.timer|root|root|644|systemd' \
    'artifact|config|backup/rumaq-backup.sh|/usr/local/sbin/rumaq-backup|root|root|755|shell' \
    'artifact|config|backup/rumaq-restore.sh|/usr/local/sbin/rumaq-restore|root|root|755|shell' \
    'dir|/var/lib/rumaq-ops|root|root|755' \
    'enable_now|rumaq-backup.timer' \
    'reset_failed|rumaq-backup.service'; do
    if grep -qxF -- "${row}" "${MANIFEST}"; then
        ok
    else
        bad "rumaq/manifest missing row: [${row}]"
    fi
done

finish
