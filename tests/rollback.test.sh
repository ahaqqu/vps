#!/usr/bin/env bash
# tests/rollback.test.sh
#
# Invariant under test: a failed apply leaves the box exactly as it found it, and
# a recorded previous state is always restorable. Adversarial cases: a failure
# injected after some files were already replaced (must restore every one of
# them, not only the last); a crash that left a transaction in `applying` (the
# next pass must recover it before applying anything); and an explicit
# `--rollback` after a successful apply (must step back to the previous state
# even when the checkout is dirty or on another branch, because an operator
# rolling back must not need to repair git first).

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

# --- 1. a failure after two replacements restores both -----------------------
case_dir injected
run_apply
assert_status 0 "baseline apply"
cp "${ROOT}/etc/systemd/system/kajianq-api.service" "${SANDBOX}/api.before"
cp "${ROOT}/etc/systemd/system/kajianq-cron.service" "${SANDBOX}/cron.before"
cp "${ROOT}/etc/systemd/system/kajianq-backup.service" "${SANDBOX}/backup.before"

for unit in kajianq-api kajianq-cron kajianq-backup; do
    printf '\n# changed %s\n' "${unit}" >>"${REPO}/kajianq/systemd/${unit}.service"
done
commit_repo "change three units"

export VPS_APPLY_FAIL_AFTER=2
run_apply
unset VPS_APPLY_FAIL_AFTER
assert_ne "${LAST_STATUS}" "0" "injected failure fails the apply"
assert_contains "${LAST_OUTPUT}" "injected failure after 2 change(s)" "names the injection"
assert_contains "${LAST_OUTPUT}" "rollback complete" "reports the rollback"
assert_file_eq "${ROOT}/etc/systemd/system/kajianq-api.service" "${SANDBOX}/api.before" \
    "first replaced unit restored"
assert_file_eq "${ROOT}/etc/systemd/system/kajianq-cron.service" "${SANDBOX}/cron.before" \
    "second replaced unit restored"
assert_file_eq "${ROOT}/etc/systemd/system/kajianq-backup.service" "${SANDBOX}/backup.before" \
    "untouched unit still unchanged"
failed_txn="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)"
assert_contains "$(cat "${failed_txn}/meta")" "status=rolled_back" "failed transaction marked rolled back"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied")" "commit=$(git -C "${REPO}" rev-parse HEAD~1)" \
    "the applied state still names the last successful commit"

# --- 2. crash recovery: an `applying` transaction is rolled back first -------
case_dir recovery
run_apply
assert_status 0 "baseline apply"
cp "${ROOT}/etc/systemd/system/kajianq-api.service" "${SANDBOX}/api.expected"
crashed="${ROOT}/var/lib/vps/transactions/20200101T000000Z-deadbeefcafe-1"
mkdir -p "${crashed}/previous"
printf 'status=applying\ncommit=deadbeefcafebabe\nstarted=2020-01-01T00:00:00Z\n' >"${crashed}/meta"
printf 'modify|%s|previous/0\n' "${ROOT}/etc/systemd/system/kajianq-api.service" >"${crashed}/journal"
cp "${SANDBOX}/api.expected" "${crashed}/previous/0"
# Simulate a half-written replacement left by the crash.
printf 'half written\n' >"${ROOT}/etc/systemd/system/kajianq-api.service"

run_apply
assert_status 0 "apply after an interrupted transaction"
assert_contains "${LAST_OUTPUT}" "recovering interrupted transaction" "recovery is reported"
assert_file_eq "${ROOT}/etc/systemd/system/kajianq-api.service" "${SANDBOX}/api.expected" \
    "the interrupted transaction's file was restored"
assert_contains "$(cat "${crashed}/meta")" "status=rolled_back" "stale transaction marked rolled back"

# --- 3. explicit rollback steps back one applied transaction ----------------
case_dir drill
run_apply
assert_status 0 "baseline apply"
assert_file_exists "${ROOT}/etc/systemd/system/kajianq-api.service"

# Make the checkout dirty and switch branch: a rollback must not depend on git.
printf '\n# changed\n' >>"${REPO}/kajianq/systemd/kajianq-api.service"
commit_repo "one unit change"
run_apply
assert_status 0 "change applied"
assert_contains "$(cat "${ROOT}/etc/systemd/system/kajianq-api.service")" "# changed" "change installed"

git -C "${REPO}" checkout -q -b operator/rollback
touch "${REPO}/scratch.txt"
run_apply --rollback
assert_status 0 "rollback succeeds on a dirty feature-branch checkout"
assert_not_contains "$(cat "${ROOT}/etc/systemd/system/kajianq-api.service")" "# changed" \
    "rollback restored the previous bytes"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied")" "rolled_back_transaction=" "state records the rollback"

# A second rollback steps back to the state before the first apply: the files
# this repository created are removed again.
run_apply --rollback
assert_status 0 "second rollback"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"
assert_no_file "${ROOT}/etc/nginx/sites-available/kajianq.conf"
if [ -e "${ROOT}/etc/nginx/sites-enabled/kajianq.conf" ]; then
    bad "sites-enabled link survived a full rollback"
else
    ok
fi

run_apply --rollback
assert_ne "${LAST_STATUS}" "0" "rollback with no applied transaction is refused"
assert_contains "${LAST_OUTPUT}" "no applied transaction to roll back" "names the reason"

# --- 4. --rollback recovers a crash-left transaction first ------------------
# T1 is applied; a fabricated T2 is `applying` and half-modified the same unit.
# Rolling T1 back without recovering T2 would leave the newer transaction
# unrolled and the older one undone, so recovery must come first.
case_dir rollback-applying
run_apply
assert_status 0 "baseline apply"
t1="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)"
crashed="${ROOT}/var/lib/vps/transactions/20200101T000001Z-feedfacecafe-2"
mkdir -p "${crashed}/previous"
printf 'status=applying\ncommit=feedfacecafebabe\nstarted=2020-01-01T00:00:01Z\n' >"${crashed}/meta"
printf 'modify|%s|previous/0\n' "${ROOT}/etc/systemd/system/kajianq-api.service" >"${crashed}/journal"
cp "${ROOT}/etc/systemd/system/kajianq-api.service" "${crashed}/previous/0"
printf 'half written by the crash\n' >"${ROOT}/etc/systemd/system/kajianq-api.service"

run_apply --rollback
assert_status 0 "rollback recovers the interrupted transaction first"
assert_contains "${LAST_OUTPUT}" "recovering interrupted transaction" "the crash-left transaction is recovered"
assert_contains "$(cat "${crashed}/meta")" "status=rolled_back" "the newer transaction is rolled back"
assert_contains "$(cat "${t1}/meta")" "status=rolled_back" "the applied transaction is then rolled back"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"

# --- 5. a rollback refuses when recovery cannot trust the crashed journal ---
case_dir rollback-unrecoverable
run_apply
assert_status 0 "baseline apply"
t1="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)"
crashed="${ROOT}/var/lib/vps/transactions/20200101T000002Z-feedfacecafe-3"
mkdir -p "${crashed}/previous"
printf 'status=applying\ncommit=feedfacecafebabe\nstarted=2020-01-01T00:00:02Z\n' >"${crashed}/meta"
printf 'frobnicate|unknown\n' >"${crashed}/journal"
run_apply --rollback
assert_ne "${LAST_STATUS}" "0" "an unrecoverable interrupted transaction refuses the rollback"
assert_contains "${LAST_OUTPUT}" "cannot recover interrupted transaction" "names the recovery failure"
assert_contains "$(cat "${t1}/meta")" "status=applied" "the older applied transaction is left alone"
assert_file_exists "${ROOT}/etc/systemd/system/kajianq-api.service"

finish
