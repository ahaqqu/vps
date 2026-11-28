#!/usr/bin/env bash
# tests/service-state.test.sh
#
# Invariant under test: rollback restores the service side effects, not only the
# files. A pass that enables a unit and then fails must disable it again; an
# `enable --now` must also be stopped. A declared `disable_now` stops and disables
# an active unit, remains a no-op once paused, and rolls back to the prior state.
# The pre-state (`is-enabled`, `is-active`)
# is recorded before the action, which is what makes the reversal know whether
# the unit was already enabled or active. A fake systemctl keeps the state and
# fails on demand, so no test touches the host's systemd.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo
make_fake_systemctl

# --- baseline: everything the manifest enables is on ------------------------
run_apply
assert_status 0 "baseline apply"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-api.service.enabled"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-cron.timer.enabled"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.enabled"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.active"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/vps-apply.timer.enabled"

# --- drift: two units are disabled, then a pass enables them and fails ------
rm -f "${SYSTEMCTL_STATE_DIR}/kajianq-api.service.enabled"
rm -f "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.enabled" \
    "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.active"
cp "${ROOT}/etc/systemd/system/kajianq-backup.service" "${SANDBOX}/backup.before"

printf '\\n# changed so reset-failed runs\\n' >>"${REPO}/kajianq/systemd/kajianq-backup.service"
commit_repo "change the backup unit"
# reset-failed is the last service action, so the two enables above it have
# already succeeded when the injection fires.
export SYSTEMCTL_FAIL_MATCH="reset-failed kajianq-backup.service"
run_apply
unset SYSTEMCTL_FAIL_MATCH
assert_ne "${LAST_STATUS}" "0" "the injected service-action failure fails the apply"
assert_contains "${LAST_OUTPUT}" "rollback complete" "the transaction is rolled back"
assert_file_eq "${ROOT}/etc/systemd/system/kajianq-backup.service" "${SANDBOX}/backup.before" \
    "the changed unit file is restored"

# --- the enable and enable --now side effects are reversed ------------------
assert_no_file "${SYSTEMCTL_STATE_DIR}/kajianq-api.service.enabled"
assert_no_file "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.enabled"
assert_no_file "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.active"
assert_contains "$(cat "${STUB_LOG}")" "systemctl disable kajianq-api.service" \
    "the unit enabled by the failed pass is disabled again"
assert_contains "$(cat "${STUB_LOG}")" "systemctl stop kajianq-backup.timer" \
    "the timer started by enable --now is stopped"
assert_contains "$(cat "${STUB_LOG}")" "systemctl disable kajianq-backup.timer" \
    "the timer enabled by enable --now is disabled again"

# --- the journal records what the units looked like before ------------------
failed_txn="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)"
assert_contains "$(cat "${failed_txn}/journal")" "svc-pre|kajianq-api.service|disabled|" \
    "the disabled-before state is journaled"
assert_contains "$(cat "${failed_txn}/journal")" "svc|enable|kajianq-api.service" \
    "the enable action is journaled"
assert_contains "$(cat "${failed_txn}/journal")" "svc|enable-now|kajianq-backup.timer" \
    "the enable --now action is journaled"
assert_contains "$(cat "${failed_txn}/meta")" "status=rolled_back" "the transaction is marked rolled back"

# --- units that were already enabled are not touched on a no-op pass --------
run_apply
assert_status 0 "the retry applies"
before="$(grep -c 'systemctl disable' "${STUB_LOG}" || true)"
run_apply
assert_status 0 "a no-op pass after the retry"
after="$(grep -c 'systemctl disable' "${STUB_LOG}" || true)"
assert_eq "${after}" "${before}" "a no-op pass disables nothing"

# --- disable_now pauses an active timer and rolls back completely ------------
sed -i 's/^enable_now|kajianq-backup.timer$/disable_now|kajianq-backup.timer/' "${REPO}/kajianq/manifest"
printf '\\n# changed so reset-failed runs after the pause\\n' >>"${REPO}/kajianq/systemd/kajianq-backup.service"
commit_repo "pause the backup timer"
export SYSTEMCTL_FAIL_MATCH="reset-failed kajianq-backup.service"
run_apply
unset SYSTEMCTL_FAIL_MATCH
assert_ne "${LAST_STATUS}" "0" "a failure after disable_now fails the apply"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.enabled" \
    "rollback re-enables a timer paused by the failed pass"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.active" \
    "rollback restarts a timer paused by the failed pass"
failed_txn="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)"
assert_contains "$(cat "${failed_txn}/journal")" "svc|disable-now|kajianq-backup.timer" \
    "the disable_now action is journaled"

run_apply
assert_status 0 "the disable_now retry applies"
assert_no_file "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.enabled"
assert_no_file "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.active"
assert_contains "$(cat "${STUB_LOG}")" "systemctl disable --now kajianq-backup.timer" \
    "the declared pause disables and stops the timer"
before="$(grep -c 'systemctl disable' "${STUB_LOG}" || true)"
run_apply
assert_status 0 "an already-paused timer is a no-op"
after="$(grep -c 'systemctl disable' "${STUB_LOG}" || true)"
assert_eq "${after}" "${before}" "a persistent pause does not repeat systemctl changes"

run_apply --rollback
assert_status 0 "rollback of an applied disable_now"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.enabled" \
    "rollback restores the previously enabled timer"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-backup.timer.active" \
    "rollback restores the previously active timer"

finish
