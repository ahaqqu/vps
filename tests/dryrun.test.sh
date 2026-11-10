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


# --- B3: the install refuses a destination-type conflict -------------------
# A symlink where a regular file is declared (and the reverse) is a refusal, not
# a silent replace or unlink; the dry-run plan must say so before an install.
SANDBOX="${SANDBOX}/conflict"
mkdir -p "${SANDBOX}"
LOG="${SANDBOX}/apply.log"
make_root
make_env
make_repo
rm -f "${ROOT}/etc/systemd/system/kajianq-api.service"
ln -s /dev/null "${ROOT}/etc/systemd/system/kajianq-api.service"
run_apply --dry-run
assert_status 0 "dry run reports the conflict without writing"
assert_contains "${LAST_OUTPUT}" "plan: refuse" "the plan names the refusal"
assert_contains "${LAST_OUTPUT}" "symlink where a regular file is declared" "the plan names the conflict"

run_apply
assert_ne "${LAST_STATUS}" "0" "the install refuses the conflicting destination"
assert_contains "${LAST_OUTPUT}" "symlink where a regular file is declared" "the install names the conflict"
if [ -L "${ROOT}/etc/systemd/system/kajianq-api.service" ]; then ok; else bad "the conflicting symlink was replaced"; fi

# --- a commit that changes a sourced lib AND a manifest applies on first pass
# The applier sources bin/lib.sh — the namespace map and every other rule — at
# startup, then fast-forwards the checkout, then parses the commit's manifests.
# A merged commit that adds both a namespace and the dir rows needing it used
# to fail its first pass (the rules were one revision stale) and only converged
# on the next timer tick — the box incident of 2026-11-11. The post-ff re-exec
# must make that same pass succeed.
SANDBOX="${SANDBOX}/skew"
mkdir -p "${SANDBOX}"
LOG="${SANDBOX}/apply.log"
make_root
make_env
make_repo
clone_other
mkdir -p "${OTHER}/skewlib"
cat >"${OTHER}/skewlib/README.md" <<'EOF'
# skewlib — fixture-only project for the dry-run skew regression test

Owns nothing real: one directory row that exists to prove the post-ff re-exec
re-loads the namespace map in the same pass that first sees a merged
lib+manifest commit (box incident 2026-11-11).
EOF
cat >"${OTHER}/skewlib/manifest" <<'EOF'
project|skewlib
dir|/srv/skewlib|root|root|755
EOF
cat >>"${OTHER}/bin/lib/manifest.sh" <<'EOF'
# fixture-only namespace for the skew regression test
VPS_DIR_NAMESPACE_skewlib="/srv/skewlib"
EOF
git -C "${OTHER}" add -A
git -C "${OTHER}" -c user.name=test -c user.email=test@example.org commit -qm "fixture: skew — namespace and dir rows land in one commit"
git -C "${OTHER}" push -q origin main
# The checkout is one revision behind: this pass fast-forwards, then parses the
# commit that introduced both the dir rows and the namespace allowing them.
run_apply --dry-run
assert_status 0 "a lib+manifest commit applies on the pass that sees it (post-ff re-exec)"
assert_contains "${LAST_OUTPUT}" "fast-forwarding" "the pass fast-forwarded before parsing"
assert_contains "${LAST_OUTPUT}" "no changes made (dry-run)" "the re-executed pass still writes nothing"

finish
