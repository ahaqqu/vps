#!/usr/bin/env bash
# tests/protection.test.sh
#
# Invariant under test (C1): arming the timer is a recorded decision, not a
# default. bin/bootstrap refuses when the repository does not answer with an
# enforced protection rule and --accept-unprotected was not passed; the applier
# (which the timer cannot pass a flag to) refuses to re-arm without a recorded
# decision; --status reports the accepted gap. A stub `gh` supplies the probe
# answer so no test talks to GitHub.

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
    make_fake_systemctl
    export GH_TOKEN=test-token
}

run_bootstrap() {
    LAST_STATUS=0
    "${REPO}/bin/bootstrap" --root "${ROOT}" "$@" >"${LOG}" 2>&1 || LAST_STATUS=$?
    LAST_OUTPUT="$(cat "${LOG}")"
}

# --- 1. protection absent, no flag: bootstrap refuses before installing ----
case_dir absent-refused
rm -f "${ROOT}/var/lib/vps/protection"
export STUB_GH_PROTECTION=absent
run_bootstrap
assert_ne "${LAST_STATUS}" "0" "bootstrap refuses without protection or a flag"
assert_contains "${LAST_OUTPUT}" "refusing to arm vps-apply.timer" "names the arming refusal"
assert_contains "${LAST_OUTPUT}" "GitHub Pro" "explains the paid-protection option"
assert_contains "${LAST_OUTPUT}" "make the repository public" "explains the public-repo option"
assert_contains "${LAST_OUTPUT}" "--accept-unprotected" "explains the accepted-risk option"
assert_no_file "${ROOT}/var/lib/vps/protection"
assert_no_file "${ROOT}/usr/local/sbin/vps-apply"
assert_no_file "${ROOT}/etc/systemd/system/vps-apply.timer"

# --- 2. protection unknown (no usable answer): also refused ----------------
case_dir unknown-refused
rm -f "${ROOT}/var/lib/vps/protection"
export STUB_GH_PROTECTION=unknown
run_bootstrap
assert_ne "${LAST_STATUS}" "0" "an unknown protection answer refuses"
assert_contains "${LAST_OUTPUT}" "branch protection is unknown" "names the unknown answer"
assert_no_file "${ROOT}/var/lib/vps/protection"

# --- 3. protection enforced: no flag needed --------------------------------
case_dir enforced
rm -f "${ROOT}/var/lib/vps/protection"
# A fresh box has no KajianQ state root: the first apply validates a site that
# points a temp path into it before any `dir` row installs, so bootstrap has to
# create the parent. The bootstrap below only succeeds if it does.
rm -rf "${ROOT}/var/lib/kajianq"
export STUB_GH_PROTECTION=enforced
run_bootstrap
assert_status 0 "bootstrap with enforced protection"
assert_contains "$(cat "${ROOT}/var/lib/vps/protection")" "state=enforced" "the enforced decision is recorded"
assert_file_exists "${ROOT}/etc/systemd/system/vps-apply.timer"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/vps-apply.timer.enabled" "the timer is armed by the first apply"
if [ -d "${ROOT}/var/lib/kajianq" ]; then ok; else bad "bootstrap did not create the KajianQ state root"; fi
assert_contains "${LAST_OUTPUT}" "would ensure deploy identity homepage-deploy" \
    "bootstrap creates the per-app deploy identities before the first apply"
assert_contains "${LAST_OUTPUT}" "would ensure deploy identity rumaq-deploy" \
    "bootstrap creates rumaq's own identity"

# --- 4. explicit accepted risk: loud, recorded, and applies ----------------
case_dir accepted
rm -f "${ROOT}/var/lib/vps/protection"
export STUB_GH_PROTECTION=absent
run_bootstrap --accept-unprotected
assert_status 0 "bootstrap accepts the risk with the flag"
assert_contains "$(cat "${ROOT}/var/lib/vps/protection")" "state=accepted-unprotected" \
    "the accepted risk is recorded"
assert_contains "${LAST_OUTPUT}" "ACCEPTED RISK" "the risk is printed, not hidden"
assert_contains "${LAST_OUTPUT}" "merge rights to it equal root" "says what the risk means"
assert_file_exists "${ROOT}/etc/systemd/system/vps-apply.timer"

# --- 5. the applier refuses to re-arm without a decision -------------------
case_dir applier-refuses
rm -f "${ROOT}/var/lib/vps/protection"
run_apply
assert_ne "${LAST_STATUS}" "0" "an apply that would arm the timer refuses without a decision"
assert_contains "${LAST_OUTPUT}" "refusing to arm vps-apply.timer" "names the missing decision"
assert_no_file "${ROOT}/etc/systemd/system/vps-apply.timer"

run_apply --check
assert_status 0 "--check never arms, so it needs no decision"

run_apply --accept-unprotected
assert_status 0 "an explicit --accept-unprotected records the decision and applies"
assert_contains "$(cat "${ROOT}/var/lib/vps/protection")" "state=accepted-unprotected" \
    "the applier records the accepted decision"
assert_file_exists "${ROOT}/etc/systemd/system/vps-apply.timer"

# --- 6. --status reports the gap -------------------------------------------
run_apply --status
assert_status 0 "--status works without root"
assert_contains "${LAST_OUTPUT}" "branch protection: accepted-unprotected" "status prints the decision"
assert_contains "${LAST_OUTPUT}" "NO enforced review" "status states the operational consequence"

finish
