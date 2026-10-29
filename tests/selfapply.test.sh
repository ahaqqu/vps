#!/usr/bin/env bash
# tests/selfapply.test.sh
#
# Invariant under test: the applier's own wrapper, unit and timer are ordinary
# manifest artifacts, so a pull request that edits them is applied like any
# other file. Before this, only bin/bootstrap installed them once — a reviewed
# schedule or hardening edit never reached the box. The test changes both the
# timer and the wrapper and asserts the installed copies follow and that
# daemon-reload is planned.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo

run_apply
assert_status 0 "baseline apply"
assert_file_eq "${ROOT}/usr/local/sbin/vps-apply" "${REPO}/vps/bin/vps-apply" \
    "the wrapper is installed from the manifest"
assert_file_eq "${ROOT}/etc/systemd/system/vps-apply.service" "${REPO}/vps/systemd/vps-apply.service" \
    "the applier unit is installed from the manifest"
assert_file_eq "${ROOT}/etc/systemd/system/vps-apply.timer" "${REPO}/vps/systemd/vps-apply.timer" \
    "the timer is installed from the manifest"
assert_eq "$(stat -c '%a' "${ROOT}/usr/local/sbin/vps-apply")" "755" "the wrapper keeps its mode"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "vps|file|/etc/systemd/system/vps-apply.timer" \
    "the applied set carries the applier's own artifacts"
assert_contains "${LAST_OUTPUT}" "fixture: would run: systemctl daemon-reload" "daemon-reload is planned for unit changes"

# --- a PR edit to the timer schedule applies --------------------------------
sed -i 's/^OnCalendar=.*/OnCalendar=*:0\/5/' "${REPO}/vps/systemd/vps-apply.timer"
printf '\\n# hardening note\\n' >>"${REPO}/vps/bin/vps-apply"
commit_repo "tighten the applier's own timer and wrapper"
run_apply
assert_status 0 "apply after the applier's own files changed"
assert_contains "$(cat "${ROOT}/etc/systemd/system/vps-apply.timer")" "OnCalendar=*:0/5" \
    "the new schedule is installed"
assert_contains "$(cat "${ROOT}/usr/local/sbin/vps-apply")" "hardening note" \
    "the edited wrapper is installed"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "vps|file|/etc/systemd/system/vps-apply.timer" \
    "the applied set still records the timer"

# --- bootstrap installs from the same vps/ project -------------------------
# shellcheck disable=SC2016  # the bootstrap source is checked literally
assert_contains "$(cat "${REPO_UNDER_TEST}/bin/bootstrap")" '${REPO}/vps/bin/vps-apply' \
    "bootstrap installs the wrapper from vps/"
# shellcheck disable=SC2016  # the bootstrap source is checked literally
assert_contains "$(cat "${REPO_UNDER_TEST}/bin/bootstrap")" '${REPO}/vps/systemd/vps-apply.service' \
    "bootstrap installs the unit from vps/"

finish
