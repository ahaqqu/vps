#!/usr/bin/env bash
# tests/real-tools.test.sh
#
# Invariant under test: the applier's systemd validator is not a stub in
# production. This file puts the real `systemd-analyze` on PATH (nginx,
# logrotate, visudo and shellcheck stay stubbed) and proves the shipped units
# pass and a malformed unit is refused. The second half is the trap —
# `systemd-analyze verify` reports a bad directive as a warning and exits 0 on
# some versions, so a gate that trusted only the exit code would install the
# malformed unit. The applier promotes those parse messages to failures; this
# test pins that promotion.
#
# The sudoers grant is validated against the box's own sudo version by
# tests/sudoers-container.sh: newer sudo removed a deprecated option the grant
# still uses, so the runner's visudo is not the judge of this file.
#
# Skips (exit 0 with SKIP) where systemd-analyze is not installed; CI has it.

set -uo pipefail
# shellcheck disable=SC2119
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

if ! command -v systemd-analyze >/dev/null 2>&1; then
    printf 'SKIP real-tools.test.sh (systemd-analyze is not installed)\n'
    exit 0
fi

new_sandbox
make_root
make_env
make_repo
make_stubs
# The real systemd-analyze; visudo and shellcheck stay stubbed so the file is
# about one tool.
rm -f "${STUB_DIR}/systemd-analyze"

run_apply --check
assert_status 0 "the shipped units pass the real systemd validator"

# --- a malformed unit is refused even when the tool exits 0 -----------------
printf '\nType=bogus\n' >>"${REPO}/kajianq/systemd/kajianq-api.service"
run_apply --check
assert_ne "${LAST_STATUS}" "0" "a malformed unit is refused"
assert_contains "${LAST_OUTPUT}" "systemd-analyze reported a defect" "the parse warning is promoted to an error"

finish
