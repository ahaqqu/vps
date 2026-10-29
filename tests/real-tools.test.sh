#!/usr/bin/env bash
# tests/real-tools.test.sh
#
# Invariant under test: the applier's validators are not stubs in production.
# This file puts the real `systemd-analyze` and `visudo` on PATH (only nginx and
# logrotate stay stubbed) and proves two things: the shipped units and grant
# pass, and a malformed unit or grant is refused. The second half is the trap —
# `systemd-analyze verify` reports a bad directive as a warning and exits 0 on
# some versions, so a gate that trusted only the exit code would install the
# malformed unit. The applier promotes those parse messages to failures; this
# test pins that promotion.
#
# Skips (exit 0 with SKIP) where the tools are not installed; CI installs them.

set -uo pipefail
# shellcheck disable=SC2119
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

if ! command -v systemd-analyze >/dev/null 2>&1 || ! command -v visudo >/dev/null 2>&1; then
    printf 'SKIP real-tools.test.sh (systemd-analyze or visudo is not installed)\n'
    exit 0
fi

new_sandbox
make_root
make_env
make_repo
make_stubs
# Real tools for the two validators this file is about.
rm -f "${STUB_DIR}/systemd-analyze" "${STUB_DIR}/visudo" "${STUB_DIR}/shellcheck"

run_apply --check
assert_status 0 "the shipped units and grant pass the real validators"

# --- a malformed unit is refused even when the tool exits 0 -----------------
printf '\nType=bogus\n' >>"${REPO}/kajianq/systemd/kajianq-api.service"
run_apply --check
assert_ne "${LAST_STATUS}" "0" "a malformed unit is refused"
assert_contains "${LAST_OUTPUT}" "systemd-analyze reported a defect" "the parse warning is promoted to an error"

# --- a malformed grant is refused by visudo --------------------------------
git -C "${REPO}" checkout -q -- kajianq/systemd/kajianq-api.service
sed -i 's/NOPASSWD:/NOPASSWD /' "${REPO}/kajianq/sudoers/kajianq-deploy"
run_apply --check
assert_ne "${LAST_STATUS}" "0" "a malformed sudoers grant is refused"
assert_contains "${LAST_OUTPUT}" "visudo -cf failed" "the grant failure is named"

finish
