#!/usr/bin/env bash
# tests/bootstrap-identity.test.sh
#
# Invariant under test (vps #56): `bin/bootstrap --identity <name>` ensures one
# deploy identity from vps/identities and exits — the one-time steps (checkout
# guard, protection decision, wrapper/unit install, first apply, timer) do not
# re-run, and an unknown name dies naming the row. The gunbatte-dir install
# stays part of the full run's flow, visible as a step in a dry run.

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
    export STUB_GH_PROTECTION=enforced
}

run_bootstrap() {
    LAST_STATUS=0
    "${REPO}/bin/bootstrap" --root "${ROOT}" "$@" >"${LOG}" 2>&1 || LAST_STATUS=$?
    LAST_OUTPUT="$(cat "${LOG}")"
}

# --- 1. --identity ensures exactly one identity and exits --------------------
case_dir identity-only
run_bootstrap --identity rumaq-app-deploy
assert_status 0 "--identity rumaq-app-deploy succeeds"
assert_eq "$(grep -c 'would ensure deploy identity' "${LOG}")" "1" "exactly one identity line"
assert_contains "${LAST_OUTPUT}" "would ensure deploy identity rumaq-app-deploy" \
    "names the requested row"
assert_not_contains "${LAST_OUTPUT}" "branch protection" "no protection probe"
assert_not_contains "${LAST_OUTPUT}" "first apply" "no first apply"
assert_not_contains "${LAST_OUTPUT}" "vps-apply" "no wrapper, unit or timer step"
assert_not_contains "${LAST_OUTPUT}" "would: install" "no install step runs"

# --- 2. the one-time steps did not run ---------------------------------------
assert_no_file "${ROOT}/usr/local/sbin/vps-apply" "the wrapper is not installed"
assert_no_file "${ROOT}/etc/systemd/system/vps-apply.service" "the unit is not written"
assert_no_file "${ROOT}/etc/systemd/system/vps-apply.timer" "the timer is not armed"

# --- 3. an unknown identity dies naming the row ------------------------------
case_dir identity-missing
run_bootstrap --identity no-such-identity
assert_ne "${LAST_STATUS}" "0" "an unknown identity refuses"
assert_contains "${LAST_OUTPUT}" "vps/identities has no row named no-such-identity" \
    "the refusal names the missing row"

# --- 4. the full run keeps the gunbatte-dir step ------------------------------
case_dir identity-full-dry
run_bootstrap --dry-run
assert_status 0 "the full-run dry run succeeds"
assert_contains "${LAST_OUTPUT}" \
    "would: install -d -o kajianq-deploy -g kajianq-deploy -m 0755 /home/kajianq-deploy/gunbatte" \
    "the moved gunbatte-dir step is still part of the full run"
assert_contains "${LAST_OUTPUT}" "would ensure deploy identity rumaq-app-deploy" \
    "a full run still ensures every identity"

finish
