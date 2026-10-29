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

# --- check mode is the same gate, without the git guard ---------------------
case_dir check
printf '\n# __KAJIANQ_FUTURE_TOKEN__\n' >>"${REPO}/kajianq/nginx/kajianq.conf"
run_apply --check
assert_ne "${LAST_STATUS}" "0" "check mode refuses a bad render"
assert_contains "${LAST_OUTPUT}" "left unrendered" "check mode names the cause"
assert_nothing_installed "check mode failure"

finish
