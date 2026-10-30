#!/usr/bin/env bash
# tests/cutover.test.sh
#
# Invariant under test: the RumaQ env move is rehearsed with the bridge the
# runbook installs. The old units keep resolving while the file is at the new
# path, a failed apply leaves them working, and rollback restores those units
# while the bridge is still in place. Only after the new units are verified (or
# after rollback finishes) is the bridge removed and the file moved back.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
BASE="${SANDBOX}"
UNITS="rumaq-scraper.service rumaq-scraper-agent.service rumaq-scraper-selfcheck.service"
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
    OLD_ENV="${ROOT}/etc/rumaq-scraper/env"
    NEW_ENV="${ROOT}/etc/rumaq/scraper.env"
    mkdir -p "${ROOT}/etc/rumaq-scraper"
    mv "${NEW_ENV}" "${OLD_ENV}"
    chmod 600 "${OLD_ENV}"
    cp -a -- "${OLD_ENV}" "${SANDBOX}/env.before"
    for unit in ${UNITS}; do
        sed 's#EnvironmentFile=/etc/rumaq/scraper.env#EnvironmentFile=/etc/rumaq-scraper/env#' \
            "${REPO}/rumaq/systemd/${unit}" >"${ROOT}/etc/systemd/system/${unit}"
        cp -a -- "${ROOT}/etc/systemd/system/${unit}" "${SANDBOX}/${unit}.before"
    done
}

move_to_new() {
    mv "${OLD_ENV}" "${NEW_ENV}"
    chmod 600 "${NEW_ENV}"
    ln -s "${NEW_ENV}" "${OLD_ENV}"
}

move_back() {
    rm -f "${OLD_ENV}"
    mv "${NEW_ENV}" "${OLD_ENV}"
    chmod 600 "${OLD_ENV}"
    rmdir "${ROOT}/etc/rumaq" 2>/dev/null || true
}

# --- 1. the cutover installs the new units with the bridge in place ----------
case_dir cutover
move_to_new
assert_link_to "${OLD_ENV}" "${NEW_ENV}" "the bridge points at the new file"

run_apply
assert_status 0 "the first apply succeeds with the bridge in place"
for unit in ${UNITS}; do
    assert_contains "$(cat "${ROOT}/etc/systemd/system/${unit}")" \
        "EnvironmentFile=/etc/rumaq/scraper.env" "the installed ${unit} reads the new path"
done
assert_link_to "${OLD_ENV}" "${NEW_ENV}" "the bridge remains until the new units are verified"
assert_file_eq "${NEW_ENV}" "${SANDBOX}/env.before" "the moved env bytes are unchanged"

# --- 2. rollback restores the old units while the bridge still serves them ---
run_apply --rollback
assert_status 0 "rollback succeeds with the bridge in place"
for unit in ${UNITS}; do
    assert_file_eq "${ROOT}/etc/systemd/system/${unit}" "${SANDBOX}/${unit}.before" \
        "rollback restores the old ${unit}"
    assert_contains "$(cat "${ROOT}/etc/systemd/system/${unit}")" \
        "EnvironmentFile=/etc/rumaq-scraper/env" "the restored ${unit} reads the old path"
done
assert_link_to "${OLD_ENV}" "${NEW_ENV}" "the bridge is still present through rollback"
assert_file_eq "${NEW_ENV}" "${SANDBOX}/env.before" "the env file is still at the new path after rollback"

# The rollback order ends by moving the env back, not by deleting the bridge
# while the restored units still need it.
move_back
assert_no_file "${NEW_ENV}"
assert_file_eq "${OLD_ENV}" "${SANDBOX}/env.before" "the env bytes return to the old path"
for unit in ${UNITS}; do
    assert_contains "$(cat "${ROOT}/etc/systemd/system/${unit}")" \
        "EnvironmentFile=/etc/rumaq-scraper/env" "the restored ${unit} still has a readable env path"
done

# --- 3. an aborted apply leaves the bridge and the old units working --------
case_dir abort
move_to_new
printf 'frobnicate|yes\n' >>"${REPO}/rumaq/manifest"
commit_repo "a manifest the applier must refuse"
run_apply
assert_ne "${LAST_STATUS}" "0" "the malformed manifest aborts the apply"
assert_link_to "${OLD_ENV}" "${NEW_ENV}" "the bridge survives an aborted apply"
for unit in ${UNITS}; do
    assert_file_eq "${ROOT}/etc/systemd/system/${unit}" "${SANDBOX}/${unit}.before" \
        "the aborted apply leaves the old ${unit} in place"
done

# The failure branch moves the file back only after removing the bridge.
move_back
assert_no_file "${NEW_ENV}"
assert_file_eq "${OLD_ENV}" "${SANDBOX}/env.before" "the failure branch restores the old env bytes"
for unit in ${UNITS}; do
    assert_contains "$(cat "${ROOT}/etc/systemd/system/${unit}")" \
        "EnvironmentFile=/etc/rumaq-scraper/env" "the old ${unit} has its env file back"
done

finish