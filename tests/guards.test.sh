#!/usr/bin/env bash
# tests/guards.test.sh
#
# Invariant under test: the applier is a deployer of merged, committed state and
# nothing else. Adversarial cases, each of which must refuse before a single
# byte is written: a dirty tree, a feature branch, a detached HEAD, a local
# commit the protected branch does not have, a diverged history, an unreachable
# origin, a missing or empty render variable, and an env file the rest of the
# box can read. The positive control is a checkout that is merely behind: it
# must fast-forward and apply, or the guard would be "refuse everything".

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

assert_refused() {
    local what="$1" needle="$2"
    assert_ne "${LAST_STATUS}" "0" "${what} is refused"
    assert_contains "${LAST_OUTPUT}" "${needle}" "${what} names the reason"
    # Nothing is written on a refused pass: no transaction, no installed unit.
    assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"
    assert_no_file "${ROOT}/var/lib/vps/applied"
}

# 1. a dirty tree, including one untracked file
case_dir dirty
touch "${REPO}/scratch.txt"
run_apply
assert_refused "dirty checkout" "uncommitted or untracked changes"

# 2. another branch
case_dir branch
git -C "${REPO}" checkout -q -b feature/not-main
run_apply
assert_refused "feature branch" "not the protected branch"

# 3. a local commit that was never pushed (unmerged)
case_dir ahead
printf '\n# local only\n' >>"${REPO}/kajianq/systemd/kajianq-api.service"
git -C "${REPO}" add -A
git -C "${REPO}" -c user.name=t -c user.email=t@example.org commit -qm "local only"
run_apply
assert_refused "local-only commit" "not on origin/main"

# 4. a diverged history: local commit plus a different remote commit
case_dir diverged
printf '\n# local\n' >>"${REPO}/kajianq/systemd/kajianq-api.service"
git -C "${REPO}" add -A
git -C "${REPO}" -c user.name=t -c user.email=t@example.org commit -qm "local"
clone_other
printf '\n# remote\n' >>"${OTHER}/kajianq/systemd/kajianq-cron.service"
git -C "${OTHER}" add -A
git -C "${OTHER}" -c user.name=t -c user.email=t@example.org commit -qm "remote"
git -C "${OTHER}" push -q origin main
run_apply
assert_refused "diverged history" "not on origin/main"

# 5. a detached HEAD
case_dir detached
git -C "${REPO}" checkout -q --detach
run_apply
assert_refused "detached HEAD" "detached HEAD"

# 6. an origin that cannot be fetched: the applier never applies unverified state
case_dir fetchfail
git -C "${REPO}" remote set-url origin "${SANDBOX}/does-not-exist.git"
run_apply
assert_refused "unreachable origin" "cannot fetch"

# 7. a render variable the env file does not define
case_dir missingvar
sed -i '/^KAJIANQ_API_UPSTREAM=/d' "${ROOT}/etc/kajianq/proxy.env"
chmod 600 "${ROOT}/etc/kajianq/proxy.env" # sed -i re-creates the file
run_apply
assert_refused "missing render variable" "KAJIANQ_API_UPSTREAM is empty or unset"

# 8. an env file any local account could edit
case_dir envmode
chmod 644 "${ROOT}/etc/kajianq/proxy.env"
run_apply
assert_refused "group/other-readable env file" "must be 0600 or tighter"

# 9. an env file that is absent
case_dir envmissing
rm -f "${ROOT}/etc/kajianq/proxy.env"
run_apply
assert_refused "missing env file" "is missing"

# 10. positive control: behind the protected branch, clean and committed —
#     fast-forward, then apply the new commit.
case_dir behind
clone_other
printf '\n# merged remotely\n' >>"${OTHER}/kajianq/systemd/kajianq-api.service"
git -C "${OTHER}" add -A
git -C "${OTHER}" -c user.name=t -c user.email=t@example.org commit -qm "remote change"
git -C "${OTHER}" push -q origin main
remote_sha="$(git -C "${OTHER}" rev-parse HEAD)"
run_apply
assert_status 0 "checkout behind origin fast-forwards and applies"
assert_eq "$(git -C "${REPO}" rev-parse HEAD)" "${remote_sha}" "checkout fast-forwarded"
assert_contains "$(cat "${ROOT}/etc/systemd/system/kajianq-api.service")" "# merged remotely" \
    "the fast-forwarded commit's config is installed"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied")" "commit=${remote_sha}" \
    "the fast-forwarded commit is recorded"

finish
