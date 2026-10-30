#!/usr/bin/env bash
# tests/backup-marker.test.sh
#
# Invariant under test: the script kajianq-backup.service's ExecStartPre runs
# writes the start marker the deploy's provenance preflight reads, at the path
# that preflight reads it from, and replaces the previous record atomically.
#
# The marker is the only durable evidence of a run that starts and dies before
# the job body writes anything. Written in place it could be read torn by the
# deploy identity; written at another path the preflight would keep reading the
# previous success. The fixtures execute the repository script the manifest
# installs, and stub `mv` to observe the rename while the real binary performs
# it, so the record checked at the end is the record the marker produced.
# Both fixtures run under `umask 077`: the 0644 assertion then pins the
# script's own chmod, not the default umask of whoever runs it.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

MARKER="${REPO_UNDER_TEST}/kajianq/backup/kajianq-backup-pending.sh"
UNIT="${REPO_UNDER_TEST}/kajianq/systemd/kajianq-backup.service"
MANIFEST="${REPO_UNDER_TEST}/kajianq/manifest"
RESOURCES="${REPO_UNDER_TEST}/docs/RESOURCES.md"
RECORD_PATH="/var/lib/kajianq/backup-provenance"

work="$(mktemp -d "${TMPDIR:-/tmp}/kajianq-marker.XXXXXX")"
trap 'rm -rf "${work}"' EXIT

previous="status=success
started_at=1700000000
completed_at=1700000123
"
printf '%s' "${previous}" >"${work}/previous"

# --- the pending body and its mode ------------------------------------------
dir="${work}/state"
mkdir -p "${dir}"
record="${dir}/backup-provenance"
printf '%s' "${previous}" >"${record}"

( umask 077; sh "${MARKER}" "${record}" ) >/dev/null 2>&1
assert_eq "$?" "0" "the marker exits 0"

body="$(cat "${record}")"
assert_contains "${body}" "status=pending" "the marker records a pending run"
assert_eq "$(printf '%s\n' "${body}" | sed -n 's/^started_at=//p' | grep -cE '^[0-9]+$')" "1" \
    "started_at is a unix timestamp"
assert_contains "${body}" "completed_at=0" "the marker clears the previous completion"
assert_eq "$(stat -c '%a' "${record}")" "644" \
    "the record stays readable to the deploy identity that cannot write it"
assert_eq "$(ls -A "${dir}")" "backup-provenance" "no temp file survives the write"

# --- the rename, observed ----------------------------------------------------
rename_dir="${work}/rename"
mkdir -p "${rename_dir}"
rename_record="${rename_dir}/backup-provenance"
printf '%s' "${previous}" >"${rename_record}"

stub="${work}/stub"
mkdir -p "${stub}"
real_mv="$(command -v mv)"
cat >"${stub}/mv" <<'STUB'
#!/bin/sh
[ -n "${MV_LOG:-}" ] && [ -n "${MV_BEFORE:-}" ] && [ -n "${REAL_MV:-}" ] || exit 1
: >"${MV_LOG}"
for arg in "$@"; do printf '%s\n' "${arg}" >>"${MV_LOG}"; done
dest=""
for arg in "$@"; do dest="${arg}"; done
cp -- "${dest}" "${MV_BEFORE}" 2>/dev/null || :
exec "${REAL_MV}" "$@"
STUB
chmod 0755 "${stub}/mv"

( umask 077; PATH="${stub}:${PATH}" MV_LOG="${work}/mv.log" \
    MV_BEFORE="${work}/mv.before" REAL_MV="${real_mv}" \
    sh "${MARKER}" "${rename_record}" ) >/dev/null 2>&1
assert_eq "$?" "0" "the marker exits 0 with the rename observed"
assert_file_eq "${work}/mv.before" "${work}/previous" \
    "the record still held the previous success at the rename"
mapfile -t args <"${work}/mv.log"
assert_eq "${#args[@]}" "4" "mv receives exactly its force/end-of-options flags and two paths"
assert_eq "${args[0]}" "-f" "mv force-replaces the record"
assert_eq "${args[1]}" "--" "mv ends option parsing"
assert_eq "${args[3]}" "${rename_record}" "mv's destination is the record path"
assert_eq "$(dirname "${args[2]}")" "${rename_dir}" \
    "the temp file sits in the record's own directory, so the rename is atomic"
assert_ne "${args[2]}" "${rename_record}" "the temp file is not the record itself"
assert_contains "$(cat "${rename_record}")" "status=pending" \
    "the rename installs the pending body"
assert_eq "$(ls -A "${rename_dir}")" "backup-provenance" \
    "the temp file is gone after the rename"

# --- the path the unit and the preflight agree on ---------------------------
rule="$(grep -v '^[[:space:]]*#' "${MARKER}")"
assert_contains "${rule}" "RECORD=\"\${1:-${RECORD_PATH}}\"" \
    "the marker defaults to the path the deploy preflight reads"
assert_not_contains "${rule}" "/srv/kajianq" \
    "the record never lives under the deploy-owned tree"
assert_not_contains "${rule}" "mkdir" \
    "the marker does not create the record directory"
assert_contains "$(grep -v '^[[:space:]]*#' "${UNIT}")" \
    "ExecStartPre=/usr/local/sbin/kajianq-backup-pending" \
    "the unit runs the installed marker before the job body"
assert_contains "$(grep -v '^[[:space:]]*#' "${UNIT}")" \
    "EnvironmentFile=-/etc/kajianq/backup.env" \
    "the env file is optional so the marker lands when it is missing"
assert_contains "$(cat "${MANIFEST}")" \
    "artifact|config|backup/kajianq-backup-pending.sh|/usr/local/sbin/kajianq-backup-pending|root|root|755|shell" \
    "the manifest installs the marker root:root 755 at the ExecStartPre path"
assert_contains "$(cat "${MANIFEST}")" "/var/lib/kajianq" \
    "the manifest claims the directory the record lives in"
assert_contains "$(cat "${RESOURCES}")" "${RECORD_PATH}" \
    "RESOURCES names the path the deploy preflight reads"

finish
