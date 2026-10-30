#!/usr/bin/env bash
# tests/retire.test.sh
#
# Invariant under test: a `retire|` row deletes one named legacy file the
# applier never installed only while its bytes still hash to the pinned sha256,
# journals it for rollback, and re-parses the installed sudoers tree afterwards.
# Adversarial cases: a mismatched hash (refuse before a transaction, change
# nothing), a path outside /etc/sudoers.d, a path that leaves the directory, a
# file that is not a regular file, an invalid hash, and a post-change visudo
# rejection (the whole transaction rolls back and the grant returns).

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

LEGACY=/etc/sudoers.d/rumaq-scraper-deploy

# The production row pins the real RumaQ fragment's hash. A fixture cannot
# reproduce those bytes, so each case re-pins the row to the bytes it writes:
# the mechanism under test is the comparison, not the one literal hash.
pin_retire() {
    sed -i "s#^retire|.*#retire|${1}|${2}#" "${REPO}/rumaq/manifest"
}

write_legacy() {
    printf '# legacy RumaQ grant fixture\nkajianq-deploy ALL=(root) NOPASSWD: /bin/true\n' \
        >"${ROOT}${LEGACY}"
    chmod 440 "${ROOT}${LEGACY}"
    cp -a -- "${ROOT}${LEGACY}" "${SANDBOX}/legacy.before"
    sha256sum "${ROOT}${LEGACY}" | cut -d' ' -f1
}

latest_txn() {
    find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | sort | tail -1
}

# --- 1. a matching hash retires the file, journals it, and rollback restores --
case_dir matching
legacy_sha="$(write_legacy)"
pin_retire "${LEGACY}" "${legacy_sha}"
commit_repo "pin the fixture legacy grant's bytes"

run_apply --dry-run
assert_status 0 "a dry run accepts the pinned legacy file"
assert_contains "${LAST_OUTPUT}" "legacy file, pinned sha256" "the plan names the retirement and its hash gate"
assert_contains "${LAST_OUTPUT}" "${ROOT}${LEGACY}" "the plan names the retired path"
assert_file_exists "${ROOT}${LEGACY}" "the dry run changes nothing"

run_apply
assert_status 0 "the first apply retires the pinned legacy grant"
assert_contains "${LAST_OUTPUT}" "retired: ${ROOT}${LEGACY}" "the retirement is reported"
assert_contains "${LAST_OUTPUT}" "re-checked the installed sudoers tree" "the sudoers tree is re-parsed after the change"
assert_no_file "${ROOT}${LEGACY}" "the legacy grant is gone"
assert_contains "$(cat "${STUB_LOG}")" "visudo -cf ${ROOT}/etc/sudoers" \
    "visudo -cf re-checks the root sudoers file, which reads the drop-in directory"
assert_not_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "${LEGACY}" \
    "the retired file is not recorded as an applied artifact"

txn="$(latest_txn)"
assert_contains "$(cat "${txn}/journal")" "retire|${ROOT}${LEGACY}|previous/retire-0" \
    "the retirement is journaled with its previous bytes"
assert_file_exists "${txn}/previous/retire-0" "the previous bytes are kept for rollback"

run_apply
assert_status 0 "a second pass over the retired state is a no-op"
assert_contains "${LAST_OUTPUT}" "no changes to apply" "an absent legacy file is already retired"
assert_file_exists "${ROOT}/var/lib/vps/last_pass" "the pass is recorded, no transaction is created"

run_apply --rollback
assert_status 0 "rollback restores the retired grant"
assert_file_exists "${ROOT}${LEGACY}" "the retired file is back"
assert_file_eq "${ROOT}${LEGACY}" "${SANDBOX}/legacy.before" "the restored bytes are the retired ones"

# --- 2. a mismatched hash refuses and changes nothing ------------------------
case_dir mismatch
printf '# bytes the manifest does not pin\nkajianq-deploy ALL=(root) NOPASSWD: /bin/false\n' \
    >"${ROOT}${LEGACY}"
cp -a -- "${ROOT}${LEGACY}" "${SANDBOX}/legacy.before"
run_apply
assert_ne "${LAST_STATUS}" "0" "a hash mismatch refuses the apply"
assert_contains "${LAST_OUTPUT}" "sha256 is" "the refusal prints the hash it found"
assert_contains "${LAST_OUTPUT}" "pins" "the refusal names the pinned hash"
assert_contains "${LAST_OUTPUT}" "Nothing was changed" "the refusal says nothing was written"
assert_file_eq "${ROOT}${LEGACY}" "${SANDBOX}/legacy.before" "the mismatched file is left alone"
assert_no_file "${ROOT}/var/lib/vps/applied.tsv" "no artifact is installed on a mismatch"
if [ -d "${ROOT}/var/lib/vps/transactions" ]; then
    bad "a transaction was created on a hash mismatch"
else
    ok
fi

# --- 3. a path outside the sudoers drop-in directory is refused --------------
case_dir paths
hex64="$(printf 'a%.0s' {1..64})"
set_retire() {
    pin_retire "$1" "$2"
    commit_repo "retire row: $1"
    run_apply
}

set_retire /etc/passwd "${hex64}"
assert_ne "${LAST_STATUS}" "0" "a path outside /etc/sudoers.d is refused"
assert_contains "${LAST_OUTPUT}" "must be under /etc/sudoers.d" "the refusal names the allowed directory"

set_retire /etc/sudoers.d/../passwd "${hex64}"
assert_ne "${LAST_STATUS}" "0" "a traversal path is refused"
assert_contains "${LAST_OUTPUT}" "absolute and clean" "the traversal is named"

set_retire /etc/sudoers.d/homepage-deploy/sub "${hex64}"
assert_ne "${LAST_STATUS}" "0" "a nested path is refused"
assert_contains "${LAST_OUTPUT}" "one file directly under /etc/sudoers.d" "the nesting is named"

set_retire /etc/sudoers.d/homepage-deploy "${hex64}"
assert_ne "${LAST_STATUS}" "0" "another project's grant cannot be retired"
assert_contains "${LAST_OUTPUT}" "does not carry project rumaq" "the cross-project refusal is named"

set_retire /etc/sudoers.d/rumaq-deploy "${hex64}"
assert_ne "${LAST_STATUS}" "0" "an artifact destination cannot also be retired"
assert_contains "${LAST_OUTPUT}" "already declared" "the duplicate destination is refused"
assert_no_file "${ROOT}/var/lib/vps/applied.tsv" "no refused manifest installs anything"

# --- 4. an invalid sha256 is refused at parse time ---------------------------
case_dir bad-hash
pin_retire "${LEGACY}" "not-a-hash"
commit_repo "retire row with an invalid hash"
run_apply
assert_ne "${LAST_STATUS}" "0" "an invalid pinned hash is refused"
assert_contains "${LAST_OUTPUT}" "64 lowercase hex" "the refusal names the hash form"
assert_no_file "${ROOT}/var/lib/vps/applied.tsv" "nothing is installed with an invalid hash"

# --- 5. a symlink at the retired path is refused -----------------------------
case_dir symlink
printf 'a real file the applier did not write\n' >"${SANDBOX}/outside"
ln -s "${SANDBOX}/outside" "${ROOT}${LEGACY}"
run_apply
assert_ne "${LAST_STATUS}" "0" "a symlink at the retired path is refused"
assert_contains "${LAST_OUTPUT}" "it is a symlink" "the refusal names the symlink"
assert_file_exists "${SANDBOX}/outside" "the symlink target is untouched"
assert_no_file "${ROOT}/var/lib/vps/applied.tsv" "nothing is installed behind the symlink"

# --- 6. a post-change visudo rejection rolls the transaction back ------------
case_dir visudo-reject
legacy_sha="$(write_legacy)"
pin_retire "${LEGACY}" "${legacy_sha}"
commit_repo "pin the fixture legacy grant's bytes"
# A visudo that accepts every staged candidate and rejects only the installed
# tree, so the failure lands after the retirement.
rm -f "${STUB_DIR}/visudo"
cat >"${STUB_DIR}/visudo" <<EOF
#!/bin/sh
echo "visudo \$*" >>"\${STUB_LOG}"
case "\$*" in
    *"${ROOT}/etc/sudoers") echo "visudo: injected tree rejection" >&2; exit 1 ;;
esac
exit 0
EOF
chmod +x "${STUB_DIR}/visudo"
run_apply
assert_ne "${LAST_STATUS}" "0" "a rejected sudoers tree fails the apply"
assert_contains "${LAST_OUTPUT}" "post-change visudo -cf" "the refusal names the re-check"
assert_contains "${LAST_OUTPUT}" "rolling back transaction" "the transaction is rolled back"
assert_file_eq "${ROOT}${LEGACY}" "${SANDBOX}/legacy.before" \
    "the retired grant is restored when the tree check fails"
assert_contains "$(cat "$(latest_txn)/meta")" "status=rolled_back" "the failed transaction is marked rolled back"

finish
