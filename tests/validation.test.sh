#!/usr/bin/env bash
# tests/validation.test.sh
#
# Invariant under test: every candidate is validated before anything is
# installed, and one failing validator refuses the whole transaction — including
# the artifacts that validated fine. The ordering trap is the point: the sudoers
# grant is the last artifact in the manifest, so a failing visudo must leave the
# earlier nginx site uninstalled. Also: a placeholder no render variable
# substitutes, and a shell syntax error in a shipped root script, must be
# refused rather than installed and discovered later.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
BASE="${SANDBOX}"
case_dir() {
    SANDBOX="${BASE}/$1"
    mkdir -p "${SANDBOX}"
    STUB_LOG="${SANDBOX}/stub.log"
    LOG="${SANDBOX}/apply.log"
    export STUB_LOG
    make_stubs
    make_root
    make_env
    make_repo
}

assert_nothing_installed() {
    local what="$1"
    assert_no_file "${ROOT}/etc/nginx/sites-available/kajianq.conf"
    assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"
    assert_no_file "${ROOT}/etc/sudoers.d/kajianq-deploy"
    assert_no_file "${ROOT}/var/lib/vps/applied"
    if [ -e "${ROOT}/var/lib/vps/transactions" ]; then
        bad "${what}: a transaction directory was created for a validation failure"
    else
        ok
    fi
}

# --- each validator can stop the whole install ------------------------------
case_dir nginx
export STUB_FAIL_NGINX=1
run_apply
unset STUB_FAIL_NGINX
assert_ne "${LAST_STATUS}" "0" "failing nginx -t refuses the apply"
assert_contains "${LAST_OUTPUT}" "nginx -t rejected the rendered config" "names the nginx failure"
assert_nothing_installed "nginx failure"

case_dir systemd
export STUB_FAIL_SYSTEMD=1
run_apply
unset STUB_FAIL_SYSTEMD
assert_ne "${LAST_STATUS}" "0" "failing systemd-analyze refuses the apply"
assert_contains "${LAST_OUTPUT}" "systemd-analyze verify failed" "names the unit failure"
assert_nothing_installed "systemd failure"

case_dir logrotate
export STUB_FAIL_LOGROTATE=1
run_apply
unset STUB_FAIL_LOGROTATE
assert_ne "${LAST_STATUS}" "0" "failing logrotate refuses the apply"
assert_contains "${LAST_OUTPUT}" "logrotate --debug failed" "names the logrotate failure"
assert_nothing_installed "logrotate failure"

# The ordering trap: the grant is the LAST artifact. If validation were
# interleaved with installation, the site would already be on disk here.
case_dir sudoers
export STUB_FAIL_VISUDO=1
run_apply
unset STUB_FAIL_VISUDO
assert_ne "${LAST_STATUS}" "0" "failing visudo refuses the apply"
assert_contains "${LAST_OUTPUT}" "visudo -cf failed" "names the sudoers failure"
assert_nothing_installed "sudoers failure"

case_dir shellcheck
export STUB_FAIL_SHELLCHECK=1
run_apply
unset STUB_FAIL_SHELLCHECK
assert_ne "${LAST_STATUS}" "0" "failing shellcheck refuses the apply"
assert_contains "${LAST_OUTPUT}" "shellcheck failed" "names the shellcheck failure"
assert_nothing_installed "shellcheck failure"

# --- a placeholder nothing substitutes --------------------------------------
case_dir placeholder
printf '\n# __KAJIANQ_FUTURE_TOKEN__\n' >>"${REPO}/kajianq/nginx/kajianq.conf"
commit_repo "add an unhandled placeholder"
run_apply
assert_ne "${LAST_STATUS}" "0" "an unrendered placeholder refuses the apply"
assert_contains "${LAST_OUTPUT}" "left unrendered" "names the leftover placeholder"
assert_nothing_installed "placeholder failure"

# --- a root script with a syntax error --------------------------------------
case_dir badshell
printf '\nif [ "unclosed"\n' >>"${REPO}/kajianq/backup/kajianq-backup-pending.sh"
commit_repo "break the marker script"
run_apply
assert_ne "${LAST_STATUS}" "0" "a shell syntax error refuses the apply"
assert_contains "${LAST_OUTPUT}" "bash -n failed" "names the shell failure"
assert_nothing_installed "shell syntax failure"

# --- A6: the validator is derived from the destination, not chosen ----------
case_dir wrong-validator
sed -i 's#|/etc/systemd/journald.conf.d/kajianq.conf|root|root|644|journald#|/etc/systemd/journald.conf.d/kajianq.conf|root|root|644|nginx#' \
    "${REPO}/kajianq/manifest"
commit_repo "journald file gated by the wrong validator"
run_apply
assert_ne "${LAST_STATUS}" "0" "a validator that does not match the destination is refused"
assert_contains "${LAST_OUTPUT}" "must use validator journald" "names the required validator"
assert_nothing_installed "validator mismatch"

case_dir no-validator
# A destination the derivation rules do not know: without the explicit none
# refusal this row would pass the manifest and install unvalidated.
printf 'artifact|config|systemd/kajianq-api.service|/etc/kajianq/kajianq-generic.conf|root|root|644|none\n' \
    >>"${REPO}/kajianq/manifest"
commit_repo "an unknown destination with no validator"
run_apply
assert_ne "${LAST_STATUS}" "0" "a file row with validator none is refused"
assert_contains "${LAST_OUTPUT}" "declares validator none" "names the mandatory-validation rule"
assert_nothing_installed "validator none"

# --- A6: postgres is checked against the server's own parameter list -------
case_dir postgres-key
printf '\nlog_conections = on\n' >>"${REPO}/kajianq/postgres/99-kajianq.conf"
commit_repo "postgres typo"
run_apply
assert_ne "${LAST_STATUS}" "0" "an unknown postgres parameter refuses the apply"
assert_contains "${LAST_OUTPUT}" "unknown postgres parameter log_conections" "names the parameter"
assert_nothing_installed "postgres typo"

case_dir postgres-tool
printf '\nlog_connections = on\n' >>"${REPO}/kajianq/postgres/99-kajianq.conf"
commit_repo "postgres change"
export STUB_FAIL_POSTGRES=1
run_apply
unset STUB_FAIL_POSTGRES
assert_ne "${LAST_STATUS}" "0" "a postgres validator that cannot run refuses the apply"
assert_contains "${LAST_OUTPUT}" "postgres --describe-config failed" "names the validator failure"
assert_nothing_installed "postgres validator failure"

# --- A6: journald has a grammar check, not a 'none' row --------------------
case_dir journald-key
printf '\nBogusKey=yes\n' >>"${REPO}/kajianq/journald/kajianq.conf"
commit_repo "journald typo"
run_apply
assert_ne "${LAST_STATUS}" "0" "an unknown journald key refuses the apply"
assert_contains "${LAST_OUTPUT}" "unknown journald key BogusKey" "names the key"
assert_nothing_installed "journald typo"

case_dir journald-value
sed -i 's/^Storage=persistent$/Storage=forever/' "${REPO}/kajianq/journald/kajianq.conf"
commit_repo "journald bad value"
run_apply
assert_ne "${LAST_STATUS}" "0" "an invalid journald value refuses the apply"
assert_contains "${LAST_OUTPUT}" "Storage=forever is not volatile|persistent|auto|none" "names the value rule"
assert_nothing_installed "journald bad value"

# --- D2: the postgres and journald validators redact rendered values --------
case_dir redact-journald
printf '[Journal]\nStorage=__KAJIANQ_SECRET__\n' >"${REPO}/kajianq/journald/kajianq-secret.conf"
printf 'KAJIANQ_SECRET=supersecretvalue\n' >>"${ROOT}/etc/kajianq/proxy.env"
sed -i 's/^requires|\(.*\)$/requires|\1 KAJIANQ_SECRET/' "${REPO}/kajianq/manifest"
printf 'artifact|render|journald/kajianq-secret.conf|/etc/systemd/journald.conf.d/kajianq-secret.conf|root|root|644|journald\n' \
    >>"${REPO}/kajianq/manifest"
commit_repo "a render row gated by the journald validator"
run_apply
assert_ne "${LAST_STATUS}" "0" "an invalid rendered journald value is refused"
assert_contains "${LAST_OUTPUT}" "Storage=[redacted] is not volatile|persistent|auto|none" \
    "the journald error redacts the rendered value"
assert_not_contains "${LAST_OUTPUT}" "supersecretvalue" "the journald error never prints the value"
assert_nothing_installed "journald redaction"

case_dir redact-postgres
printf '__KAJIANQ_SECRET__\n' >"${REPO}/kajianq/postgres/kajianq-secret.conf"
printf 'KAJIANQ_SECRET=supersecretvalue\n' >>"${ROOT}/etc/kajianq/proxy.env"
sed -i 's/^requires|\(.*\)$/requires|\1 KAJIANQ_SECRET/' "${REPO}/kajianq/manifest"
printf 'artifact|render|postgres/kajianq-secret.conf|/etc/postgresql/*/main/conf.d/99-kajianq-secret.conf|root|root|644|postgres\n' \
    >>"${REPO}/kajianq/manifest"
commit_repo "a render row gated by the postgres validator"
run_apply
assert_ne "${LAST_STATUS}" "0" "an invalid rendered postgres line is refused"
assert_contains "${LAST_OUTPUT}" "is not a key = value setting: [redacted]" \
    "the postgres error redacts the rendered line"
assert_not_contains "${LAST_OUTPUT}" "supersecretvalue" "the postgres error never prints the value"
assert_nothing_installed "postgres redaction"

# --- check mode is the same gate, without the git guard ---------------------
# The candidate is the committed tree: an uncommitted edit is not validated
# because it is not what an apply would install (A1).
case_dir check
printf '\n# __KAJIANQ_FUTURE_TOKEN__\n' >>"${REPO}/kajianq/nginx/kajianq.conf"
commit_repo "unrendered token in the site"
run_apply --check
assert_ne "${LAST_STATUS}" "0" "check mode refuses a bad render"
assert_contains "${LAST_OUTPUT}" "left unrendered" "check mode names the cause"
assert_nothing_installed "check mode failure"

# --- B4: deploy_exec is refused outside the project's own host paths -------
case_dir deploy-exec-etc
printf 'deploy_exec|/etc/evil\n' >>"${REPO}/kajianq/manifest"
commit_repo "declare an /etc deploy_exec"
run_apply
assert_ne "${LAST_STATUS}" "0" "a deploy_exec under /etc is refused"
assert_contains "${LAST_OUTPUT}" "deploy_exec must not name a file under /etc" "the refusal names the deploy_exec rule"
assert_nothing_installed "deploy_exec refusal"

case_dir deploy-exec-traversal
printf 'deploy_exec|/srv/kajianq/../etc/evil\n' >>"${REPO}/kajianq/manifest"
commit_repo "declare a traversing deploy_exec"
run_apply
assert_ne "${LAST_STATUS}" "0" "a traversing deploy_exec is refused"
assert_contains "${LAST_OUTPUT}" "deploy_exec must be an absolute path" "the refusal names the absolute-path rule"
assert_nothing_installed "deploy_exec traversal refusal"

# --- A2: a declared temp path needs its parent before validation ------------
# The parent row cannot create it in time (`nginx -t` runs before install_dirs),
# and nginx creates a declared temp path's leaf but not its parent. The applier
# refuses with the precondition named — and writes nothing — instead of letting
# nginx fail its mkdir() mid-validation. bin/bootstrap creates the parent on a
# fresh box (make_root mirrors that), so this case starts without it.
case_dir missing-temp-parent
rm -rf "${ROOT}/var/lib/kajianq"
run_apply
assert_ne "${LAST_STATUS}" "0" "a missing temp-path parent refuses the apply"
assert_contains "${LAST_OUTPUT}" \
    "client_body_temp_path /var/lib/kajianq/nginx-client-body needs its parent /var/lib/kajianq on the box before validation" \
    "the refusal names the declared path and its missing parent"
assert_no_file "${ROOT}/var/lib/kajianq"
assert_nothing_installed "missing temp-path parent"

# The same pass succeeds once the parent exists, so the refusal is about the
# precondition, not about the site.
case_dir present-temp-parent
run_apply
assert_status 0 "the apply installs once the parent exists"
if [ -d "${ROOT}/var/lib/kajianq/nginx-client-body" ]; then ok; else bad "the leaf directory was not installed"; fi

finish
