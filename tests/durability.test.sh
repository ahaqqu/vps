#!/usr/bin/env bash
# tests/durability.test.sh
#
# Invariant under test: a power loss (not just a process crash) cannot leave a
# renamed file with a journal or previous-bytes copy that was never flushed.
# The applier records every barrier through an injected spy, so this test proves
# the ORDER — previous bytes and journal entry before the rewrite, staged temp
# before the rename, destination directory after it — without a real power loss.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo

SPY="${SANDBOX}/fsync.log"
VPS_FSYNC_SPY="${SPY}" run_apply
assert_status 0 "baseline apply with the fsync spy"

# --- a real change: every barrier must be recorded in order -----------------
: >"${SPY}"
printf '\\n# durability change\\n' >>"${REPO}/kajianq/systemd/kajianq-api.service"
commit_repo "durability change"
VPS_FSYNC_SPY="${SPY}" run_apply
assert_status 0 "apply with the fsync spy"
assert_file_exists "${SPY}"

dst="${ROOT}/etc/systemd/system/kajianq-api.service"
txn="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)"
journal_line="$(grep -nF "file ${txn}/journal" "${SPY}" | head -1 | cut -d: -f1)"
all_journal_lines="$(grep -nF "file ${txn}/journal" "${SPY}" | cut -d: -f1)"
meta_line="$(grep -nF "file ${txn}/meta" "${SPY}" | head -1 | cut -d: -f1)"
previous_line="$(grep -nF "file ${txn}/previous/" "${SPY}" | head -1 | cut -d: -f1)"
txn_dir_line="$(grep -nF "dir ${txn}" "${SPY}" | head -1 | cut -d: -f1)"
tmp_line="$(grep -nF "file ${dst}.vps-apply-new" "${SPY}" | head -1 | cut -d: -f1)"
dst_dir_line="$(grep -nF "dir ${ROOT}/etc/systemd/system" "${SPY}" | head -1 | cut -d: -f1)"
state_line="$(grep -nF "file ${ROOT}/var/lib/vps/applied.tsv.tmp" "${SPY}" | head -1 | cut -d: -f1)"

assert_ne "${journal_line}" "" "the journal is fsynced"
assert_ne "${meta_line}" "" "the transaction metadata is fsynced"
assert_ne "${previous_line}" "" "the previous bytes are fsynced"
assert_ne "${txn_dir_line}" "" "the transaction directory is fsynced"
assert_ne "${tmp_line}" "" "the staged temp is fsynced before the rename"
assert_ne "${dst_dir_line}" "" "the destination directory is fsynced after the rename"
assert_ne "${state_line}" "" "the applied set is fsynced"

journal_after_previous="$(printf '%s\n' "${all_journal_lines}" | awk -v p="${previous_line:-0}" '$1 > p { print; exit }')"
if [ -n "${previous_line}" ] && [ -n "${journal_after_previous}" ]; then
    if [ "${previous_line}" -lt "${journal_after_previous}" ]; then
        ok
    else
        bad "the previous bytes must be flushed before the journal claims the modification"
    fi
fi
if [ -n "${meta_line}" ] && [ -n "${previous_line}" ]; then
    if [ "${meta_line}" -lt "${previous_line}" ]; then
        ok
    else
        bad "the transaction metadata must be flushed before any previous bytes"
    fi
fi
if [ -n "${journal_line}" ] && [ -n "${dst_dir_line}" ]; then
    if [ "${journal_line}" -lt "${dst_dir_line}" ]; then
        ok
    else
        bad "the journal must be flushed before the destination rename"
    fi
fi
if [ -n "${tmp_line}" ] && [ -n "${dst_dir_line}" ]; then
    if [ "${tmp_line}" -lt "${dst_dir_line}" ]; then
        ok
    else
        bad "the staged temp must be flushed before the destination rename"
    fi
fi

# --- no spy, no barriers run: a fixture pass still applies ------------------
run_apply
assert_status 0 "a fixture pass without the spy still applies"

finish
