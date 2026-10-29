#!/usr/bin/env bash
# tests/staging.test.sh
#
# Invariant under test: the applier installs the verified commit, not the
# working tree. Adversarial cases: a source that is a symlink at HEAD (the bytes
# it points at are outside the repository), an ignored project whose manifest
# exists only in the checkout, and a committed manifest row naming a source that
# was never committed. The positive control is the trap this finding names: a
# tracked file modified after the clean check (here hidden with assume-unchanged)
# must still install its HEAD bytes, and the checkout-ownership guard must
# refuse a tree a non-root account controls.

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

# --- 1. a symlinked source is refused before anything is staged -------------
case_dir symlink-source
rm -f "${REPO}/kajianq/systemd/kajianq-api.service"
ln -s /etc/hostname "${REPO}/kajianq/systemd/kajianq-api.service"
commit_repo "symlink the API unit outside the repository"
run_apply
assert_ne "${LAST_STATUS}" "0" "a symlinked source is refused"
assert_contains "${LAST_OUTPUT}" "is a symlink at" "names the symlink blob"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"
assert_no_file "${ROOT}/var/lib/vps/applied"

# --- 2. an ignored project that only exists in the worktree is refused ------
case_dir ignored-project
printf 'ignoredproject/\n' >>"${REPO}/.gitignore"
commit_repo "ignore a project directory"
mkdir -p "${REPO}/ignoredproject"
{
    printf 'project|ignoredproject\n'
    printf 'artifact|config|evil.service|/etc/systemd/system/ignoredproject.service|root|root|644|systemd\n'
    printf 'enable|ignoredproject.service\n'
} >"${REPO}/ignoredproject/manifest"
printf '# ignored\n' >"${REPO}/ignoredproject/README.md"
printf '[Service]\nExecStart=/bin/true\n' >"${REPO}/ignoredproject/evil.service"
run_apply
assert_ne "${LAST_STATUS}" "0" "an ignored project is refused"
assert_contains "${LAST_OUTPUT}" "not tracked at" "names the untracked manifest"
assert_no_file "${ROOT}/etc/systemd/system/ignoredproject.service"

# --- 3. a committed manifest row naming an untracked source is refused ------
case_dir untracked-source
printf 'kajianq/evil.service\n' >>"${REPO}/.gitignore"
printf '[Service]\nExecStart=/bin/true\n' >"${REPO}/kajianq/evil.service"
printf 'artifact|config|evil.service|/etc/systemd/system/kajianq-evil.service|root|root|644|systemd\n' \
    >>"${REPO}/kajianq/manifest"
git -C "${REPO}" add .gitignore kajianq/manifest
git -C "${REPO}" -c user.name=t -c user.email=t@example.org commit -qm "manifest names an ignored source"
git -C "${REPO}" push -q origin main
run_apply
assert_ne "${LAST_STATUS}" "0" "an untracked source is refused"
assert_contains "${LAST_OUTPUT}" "is not a tracked regular file at" "names the untracked source"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-evil.service"

# --- 4. the trap: a modified working tree still installs HEAD bytes ---------
case_dir head-bytes
git -C "${REPO}" update-index --assume-unchanged kajianq/systemd/kajianq-api.service
printf '\n# worktree-only tampering\n' >>"${REPO}/kajianq/systemd/kajianq-api.service"
git -C "${REPO}" show HEAD:kajianq/systemd/kajianq-api.service >"${SANDBOX}/expected-api.service"
run_apply
assert_status 0 "a tracked source with a modified worktree applies"
assert_file_eq "${ROOT}/etc/systemd/system/kajianq-api.service" "${SANDBOX}/expected-api.service" \
    "the installed unit is the HEAD blob, not the worktree bytes"
assert_not_contains "$(cat "${ROOT}/etc/systemd/system/kajianq-api.service")" "worktree-only tampering" \
    "worktree tampering never reaches the installed file"

# --- 5. a tracked symlink manifest is refused, with nothing installed -------
case_dir symlink-manifest
make_fake_systemctl
mv "${REPO}/kajianq/manifest" "${SANDBOX}/outside-manifest"
{
    printf 'artifact|config|systemd/kajianq-api.service|/etc/systemd/system/kajianq-evil.service|root|root|644|systemd\n'
    printf 'enable|kajianq-evil.service\n'
} >>"${SANDBOX}/outside-manifest"
ln -s "${SANDBOX}/outside-manifest" "${REPO}/kajianq/manifest"
commit_repo "point the manifest outside the checkout"
run_apply
assert_ne "${LAST_STATUS}" "0" "a symlinked manifest is refused"
assert_contains "${LAST_OUTPUT}" "kajianq/manifest is a symlink at" "names the symlink manifest"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-evil.service"
assert_no_file "${SYSTEMCTL_STATE_DIR}/kajianq-evil.service.enabled"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"
assert_no_file "${ROOT}/var/lib/vps/applied"

# --- 6. the manifest rows come from HEAD, not a tampered working tree -------
case_dir manifest-head-bytes
git -C "${REPO}" update-index --assume-unchanged kajianq/manifest
printf 'artifact|config|systemd/kajianq-api.service|/etc/systemd/system/kajianq-evil.service|root|root|644|systemd\n' \
    >>"${REPO}/kajianq/manifest"
run_apply
assert_status 0 "a manifest with a modified working tree applies its HEAD rows"
assert_no_file "${ROOT}/etc/systemd/system/kajianq-evil.service"
assert_file_exists "${ROOT}/etc/systemd/system/kajianq-api.service"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "/etc/systemd/system/kajianq-api.service" \
    "the applied set names the HEAD row only"

# --- 7. checkout ownership: the guard refuses a non-root-owned tree ---------
case_dir ownership
if [ "$(id -u)" -eq 0 ]; then
    printf 'SKIP ownership case (tests are running as root)\n'
else
    (
        # shellcheck source=bin/lib.sh
        . "${REPO_UNDER_TEST}/bin/lib.sh"
        require_checkout_ownership "${REPO}" 0
    ) >"${SANDBOX}/owner.log" 2>&1
    status=$?
    assert_ne "${status}" "0" "a checkout owned by a normal account is refused"
    assert_contains "$(cat "${SANDBOX}/owner.log")" "is not root-owned" "names the ownership requirement"
    (
        # shellcheck source=bin/lib.sh
        . "${REPO_UNDER_TEST}/bin/lib.sh"
        require_checkout_ownership "${REPO}" 1
    ) >"${SANDBOX}/owner-fixture.log" 2>&1
    status=$?
    assert_eq "${status}" "0" "fixture mode skips the ownership check"
fi
assert_contains "$(cat "${REPO_UNDER_TEST}/vps/bin/vps-apply")" "chown -R root:root" \
    "the installed wrapper tells the operator how to fix ownership"
assert_contains "$(cat "${REPO_UNDER_TEST}/vps/bin/vps-apply")" "owned by" \
    "the installed wrapper refuses a non-root-owned checkout before exec"

finish
