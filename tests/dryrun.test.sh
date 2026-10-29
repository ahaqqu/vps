#!/usr/bin/env bash
# tests/dryrun.test.sh
#
# Invariant under test: the modes that exist for a human and for CI cannot
# write. `--dry-run` is the guarded preview the owner runs; `--check` is the
# same validation with no git guard, so CI can run it on a pull-request
# checkout. Neither may create a transaction, install a file, or touch a
# service, and `--check` must still fail on an invalid config. `--status` must
# be readable before and after an apply.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo

# --- dry run: validates, plans, writes nothing ------------------------------
run_apply --dry-run
assert_status 0 "dry run"
assert_contains "${LAST_OUTPUT}" "no changes made (dry-run)" "dry run reports it wrote nothing"
assert_contains "${LAST_OUTPUT}" "plan: create" "dry run shows the plan"
assert_no_file "${ROOT}/etc/nginx/sites-available/kajianq.conf"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"
assert_no_file "${ROOT}/var/lib/vps/applied"
if [ -e "${ROOT}/var/lib/vps/transactions" ]; then
    bad "dry run created a transaction directory"
else
    ok
fi
assert_contains "$(cat "${STUB_LOG}")" "nginx -t -c" "dry run still validates"

# --- check mode: CI's path, no git guard, no writes -------------------------
git -C "${REPO}" checkout -q -b pull-request
touch "${REPO}/untracked-in-a-pr.txt"
run_apply --check
assert_status 0 "check on a dirty pull-request branch"
assert_contains "${LAST_OUTPUT}" "no changes made (check)" "check reports it wrote nothing"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"

# --- check mode still fails on a bad config --------------------------------
export STUB_FAIL_NGINX=1
run_apply --check
unset STUB_FAIL_NGINX
assert_ne "${LAST_STATUS}" "0" "check fails on an invalid rendered site"
assert_no_file "${ROOT}/etc/nginx/sites-available/kajianq.conf"

# --- status is readable before and after an apply ---------------------------
git -C "${REPO}" checkout -q main
git -C "${REPO}" branch -q -D pull-request
rm -f "${REPO}/untracked-in-a-pr.txt"
run_apply --status
assert_status 0 "status on an empty state"
assert_contains "${LAST_OUTPUT}" "no transaction has been applied" "empty state is stated"

run_apply
assert_status 0 "apply for the status check"
run_apply --status
assert_status 0 "status after an apply"
assert_contains "${LAST_OUTPUT}" "applied" "status lists the applied transaction"
assert_contains "${LAST_OUTPUT}" "commit=$(git -C "${REPO}" rev-parse HEAD)" "status names the commit"

# --- a bad invocation is refused -------------------------------------------
run_apply --not-a-flag
assert_ne "${LAST_STATUS}" "0" "unknown argument is refused"
assert_contains "${LAST_OUTPUT}" "unknown argument" "names the argument"

finish
