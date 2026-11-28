#!/usr/bin/env bash
# tests/removal.test.sh
#
# Invariant under test: the declared artifact set is authoritative, so a merged
# removal or rename actually leaves the box. Adversarial cases: a deleted
# manifest row (the file must be journaled and removed, and --rollback must
# restore it), a destination moved to a new path (the old path must go), a
# removed unit (its enable symlink must be removed too) and the same unit's
# rollback (the file must be restored before systemctl can re-enable it), and an
# `enable` directive with no artifact row (refused rather than enabled from
# nowhere).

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

# --- 1. a deleted row removes the installed file, and rollback restores it --
case_dir delete
run_apply
assert_status 0 "baseline apply"
cp "${ROOT}/etc/logrotate.d/kajianq-postgres" "${SANDBOX}/postgres.before"
sed -i '/logrotate\/kajianq-postgres/d' "${REPO}/kajianq/manifest"
rm -f "${REPO}/kajianq/logrotate/kajianq-postgres"
commit_repo "drop the postgres rotation"
run_apply
assert_status 0 "apply after the row was deleted"
assert_contains "${LAST_OUTPUT}" "removed: ${ROOT}/etc/logrotate.d/kajianq-postgres" "the removal is reported"
assert_no_file "${ROOT}/etc/logrotate.d/kajianq-postgres"
assert_not_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "/etc/logrotate.d/kajianq-postgres" \
    "applied.tsv no longer declares the removed destination"
txn="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)"
assert_contains "$(cat "${txn}/journal")" "remove|${ROOT}/etc/logrotate.d/kajianq-postgres|" \
    "the deletion is journaled with its previous bytes"
assert_file_exists "${txn}/previous/remove-0"

run_apply --rollback
assert_status 0 "rollback restores the deletion"
assert_file_eq "${ROOT}/etc/logrotate.d/kajianq-postgres" "${SANDBOX}/postgres.before" \
    "the deleted file's bytes are back"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "/etc/logrotate.d/kajianq-postgres" \
    "rollback restores the applied-set record too"

# --- 2. a renamed destination removes the old path --------------------------
case_dir rename
run_apply
assert_status 0 "baseline apply"
assert_file_exists "${ROOT}/etc/logrotate.d/kajianq-proxy"
sed -i 's#|/etc/logrotate.d/kajianq-proxy|#|/etc/logrotate.d/kajianq-proxy-renamed|#' "${REPO}/kajianq/manifest"
commit_repo "rename the proxy rotation destination"
run_apply
assert_status 0 "apply after the destination moved"
assert_no_file "${ROOT}/etc/logrotate.d/kajianq-proxy"
assert_file_exists "${ROOT}/etc/logrotate.d/kajianq-proxy-renamed"
assert_file_eq "${ROOT}/etc/logrotate.d/kajianq-proxy-renamed" \
    "${REPO}/kajianq/logrotate/kajianq-proxy" "the new destination has the rendered bytes"

# --- 3. a removed unit is disabled before its file is deleted ---------------
case_dir unit-removal
make_fake_systemctl
run_apply
assert_status 0 "baseline apply with a fake systemctl"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-api.service.enabled"
sed -i '/^artifact|config|systemd\/kajianq-api.service|/d' "${REPO}/kajianq/manifest"
sed -i '/^enable|kajianq-api.service$/d' "${REPO}/kajianq/manifest"
commit_repo "drop the API unit and its enable"
run_apply
assert_status 0 "apply after the unit row was removed"
assert_contains "$(cat "${STUB_LOG}")" "systemctl disable kajianq-api.service" "the unit is disabled"
assert_no_file "${SYSTEMCTL_STATE_DIR}/kajianq-api.service.enabled"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"

# --- 4. a removal rollback restores the unit file before re-enabling it ----
# Live `systemctl enable` needs the unit file, so the fake systemctl does too:
# an undo that re-enables while the file is still removed fails, and the test
# sees the unit stay disabled.
case_dir unit-rollback
make_fake_systemctl
export SYSTEMCTL_REQUIRE_UNIT_FILE=1
export SYSTEMCTL_UNIT_DIR="${ROOT}/etc/systemd/system"
run_apply
assert_status 0 "baseline apply with a file-aware systemctl"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-api.service.enabled"
sed -i '/^artifact|config|systemd\/kajianq-api.service|/d' "${REPO}/kajianq/manifest"
sed -i '/^enable|kajianq-api.service$/d' "${REPO}/kajianq/manifest"
commit_repo "drop the API unit and its enable"
run_apply
assert_status 0 "apply after the unit removal with a file-aware systemctl"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"
assert_no_file "${SYSTEMCTL_STATE_DIR}/kajianq-api.service.enabled"
removal_txn="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)"
assert_eq "$(grep -c '^svc|disable|kajianq-api.service$' "${removal_txn}/journal")" "1" \
    "the removed unit is disabled once, not once per removal row"
run_apply --rollback
assert_status 0 "rollback of the unit removal with a file-aware systemctl"
assert_file_exists "${ROOT}/etc/systemd/system/kajianq-api.service"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/kajianq-api.service.enabled"
assert_not_contains "${LAST_OUTPUT}" "could not re-enable" \
    "the rollback re-enabled after the file was restored, not before"
unset SYSTEMCTL_REQUIRE_UNIT_FILE SYSTEMCTL_UNIT_DIR

# --- 5. an enable with no artifact row is refused ---------------------------
case_dir orphan-enable
printf 'enable|ghost.service\n' >>"${REPO}/kajianq/manifest"
commit_repo "enable a unit nothing installs"
run_apply
assert_ne "${LAST_STATUS}" "0" "an enable without an artifact row is refused"
assert_contains "${LAST_OUTPUT}" "has no artifact row installing it" "names the orphan enable"
assert_no_file "${ROOT}/var/lib/vps/applied"

# --- 6. a pause with no artifact row is refused ------------------------------
case_dir orphan-disable
printf 'disable_now|ghost.service\n' >>"${REPO}/kajianq/manifest"
commit_repo "pause a unit nothing installs"
run_apply
assert_ne "${LAST_STATUS}" "0" "a disable_now without an artifact row is refused"
assert_contains "${LAST_OUTPUT}" "has no artifact row installing it" "names the orphan pause"
assert_no_file "${ROOT}/var/lib/vps/applied"

# --- 7. contradictory enable and pause rows are refused ----------------------
case_dir conflicting-service-actions
printf 'disable_now|kajianq-api.service\n' >>"${REPO}/kajianq/manifest"
commit_repo "enable and pause the same unit"
run_apply
assert_ne "${LAST_STATUS}" "0" "contradictory service actions are refused"
assert_contains "${LAST_OUTPUT}" "cannot be both enabled and disable_now" "names the conflicting unit action"
assert_no_file "${ROOT}/var/lib/vps/applied"

finish
