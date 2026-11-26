#!/usr/bin/env bash
# tests/run.sh — run every *.test.sh in its own process and fail if any fails.
#
# A file that crashes still counts as a failure and the remaining files still
# run, so one broken fixture does not hide the rest of the suite.
#
# Files run concurrently (VPS_TEST_JOBS, default: 3x the core count, max 12).
# The suite is process-spawn heavy — 27 files drive ~185 bin/apply runs, and
# the sys time of forking git, sed and sha256sum dominates the wall clock — so
# more workers than cores keeps the CPU fed (measured on a 4-core box: serial
# 8:01, 4 workers 3:15, 12 workers 2:23; past 12 the make-span regresses to
# the slowest file's contention). Every file is self-contained: its sandbox,
# stub PATH and fixture origin live under its own mktemp root, so no file's
# verdict depends on another's. The dispatch header prints as a file starts (a
# hung file is visible as the one with no output) and each file's captured
# output is printed as one block when it finishes; the summary at the end then
# walks the hash-iteration order of the bookkeeping table, so the FAIL lines'
# order is not the dispatch order — every line names its file and exit code,
# and the final `N test file(s), M failed` verdict is order-independent.
# VPS_TEST_JOBS=1 restores the serial order.

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

cores="$(nproc 2>/dev/null || printf '2')"
case "${cores}" in '' | *[!0-9]*) cores=2 ;; esac
parallel="${VPS_TEST_JOBS:-$((cores * 3))}"
case "${parallel}" in '' | *[!0-9]*) parallel=12 ;; esac
[ "${parallel}" -lt 1 ] && parallel=1
[ "${parallel}" -gt 12 ] && parallel=12

work="$(mktemp -d "${TMPDIR:-/tmp}/vps-run.XXXXXX")"
trap 'rm -rf "${work}"' EXIT

total=0
failed=0
declare -A NAME=()    # slot id -> test file basename
declare -A PID=()     # slot id -> background job pid
declare -A STATUS=()  # slot id -> exit status ('' until reaped)

reap_finished() { # print the blocks of every job that finished since last look
    local id pid status
    for id in "${!PID[@]}"; do
        [ -n "${STATUS[${id}]}" ] && continue
        pid="${PID[${id}]}"
        if ! printf '%s\n' "$(jobs -rp)" | grep -qxF "${pid}"; then
            wait "${pid}" 2>/dev/null
            status=$?
            [ -n "${status}" ] || status=143
            STATUS[${id}]="${status}"
            printf '%s\n' "$(cat "${work}/${id}.log")"
        fi
    done
}

for test_file in "${DIR}"/*.test.sh; do
    [ -f "${test_file}" ] || continue
    id="t${total}"
    total=$((total + 1))
    NAME[${id}]="$(basename "${test_file}")"
    STATUS[${id}]=""
    while [ "$(jobs -rp | wc -l)" -ge "${parallel}" ]; do
        reap_finished
        sleep 0.1
    done
    printf '== %s ==\n' "${NAME[${id}]}"
    bash "${test_file}" >"${work}/${id}.log" 2>&1 &
    PID[${id}]=$!
done

running="${total}"
while [ "${running}" -gt 0 ]; do
    reap_finished
    running=0
    for id in "${!STATUS[@]}"; do
        [ -n "${STATUS[${id}]}" ] || running=$((running + 1))
    done
    [ "${running}" -gt 0 ] && sleep 0.1
done
wait 2>/dev/null

for id in "${!NAME[@]}"; do
    [ "${STATUS[${id}]}" -ne 0 ] || continue
    failed=$((failed + 1))
    printf 'FAIL: %s (exit %s)\n' "${NAME[${id}]}" "${STATUS[${id}]}" >&2
done

printf '\n%s test file(s), %s failed\n' "${total}" "${failed}"
[ "${failed}" -eq 0 ]
