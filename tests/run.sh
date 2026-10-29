#!/usr/bin/env bash
# tests/run.sh — run every *.test.sh in its own process and fail if any fails.
#
# A file that crashes still counts as a failure and the remaining files still
# run, so one broken fixture does not hide the rest of the suite.

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
failed=0
total=0

for test_file in "${DIR}"/*.test.sh; do
    [ -f "${test_file}" ] || continue
    total=$((total + 1))
    printf '\n== %s ==\n' "$(basename "${test_file}")"
    if ! bash "${test_file}"; then
        failed=$((failed + 1))
    fi
done

printf '\n%s test file(s), %s failed\n' "${total}" "${failed}"
[ "${failed}" -eq 0 ]
