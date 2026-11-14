#!/bin/sh
# autq/backup/autq-backup.sh — the nightly encrypted backup of both AutQ
# instances' SQLite identity state (§5, §4.12, D19). Installed by the vps
# applier at /usr/local/sbin/autq-backup; scheduled by autq-backup.timer
# (03:40 — clear of kajianq's 03:15 window). One run covers production AND
# staging: both state roots are identity state, and the staging database is
# what the restore drill restores.
#
# D19 key policy: signing keys, the admin token, the audit HMAC key and the
# Google client secret are NEVER in the backup. One R2 credential + restic
# passphrase must never yield both identity data AND forgery capability — a
# lost key is a cheap forced rotation (AutQ docs/RUNBOOK-key-rotation.md),
# a stolen backed-up key is a fleet-wide compromise. The restic password
# itself needs an offline copy, or this is not a backup.
#
# WAL consistency: the live database is never copied directly — a running
# SQLite in WAL mode makes a file-level copy corrupt-prone. python3's stdlib
# sqlite3 module (the box has no sqlite3 CLI and no new packages here)
# drives the SQLite Online Backup API into a PrivateTmp scratch copy, and
# the snapshot is integrity-checked before restic is pointed at it.
#
# Configuration arrives through the unit's EnvironmentFile — optional on
# purpose (kajianq-backup.service's reasoning: a REQUIRED file fails the
# unit before anything runs, exactly when the missing file is the failure).
# This script refuses a run without RESTIC_REPOSITORY / RESTIC_PASSWORD_FILE
# and records the refusal: an unconfigured backup must look failed, not
# silent. The status record is what ops/doctor.sh reads.

set -eu

ENV_FILE=/etc/autq/backup.env
OPS_DIR=/var/lib/autq-ops
STATUS=${OPS_DIR}/backup.status
SCRATCH=$(mktemp -d /tmp/autq-backup.XXXXXX)

umask 022
mkdir -p "${OPS_DIR}"

# The status record is the durable evidence of every run: written
# atomically (fixed-name temp + rename — systemd serializes this service) at
# 0644 so the doctor reads it unprivileged. status=pending lands BEFORE the
# risky work; a run that dies mid-way leaves pending + the unit failed, and
# the EXIT trap downgrades a nonzero exit to failed — but only while the
# record still says pending, so an explicit failure reason is never
# overwritten by the trap.
record() {
    _status=$1
    _reason=$2
    {
        printf 'status=%s\n' "${_status}"
        printf 'updated_at=%s\n' "$(date +%s)"
        printf 'reason=%s\n' "${_reason}"
    } >"${STATUS}.tmp"
    chmod 0644 "${STATUS}.tmp"
    mv -f "${STATUS}.tmp" "${STATUS}"
}

# shellcheck disable=SC2154  # rc IS assigned — $? inside the single-quoted trap
trap 'rc=$?; rm -rf "${SCRATCH}"; if [ "${rc}" -ne 0 ] && grep -q "^status=pending$" "${STATUS}" 2>/dev/null; then record failed "exit ${rc}"; fi' EXIT INT TERM HUP

record pending started

# systemd already loaded the EnvironmentFile when present; a manual run
# sources the same root-only file itself (standard restic variable names, so
# the restore drill sources this file and restic just works).
# shellcheck disable=SC1090  # operator-owned env file, path is a constant above
if [ -z "${RESTIC_REPOSITORY:-}" ] || [ -z "${RESTIC_PASSWORD_FILE:-}" ]; then
    if [ -r "${ENV_FILE}" ]; then
        set -a
        . "${ENV_FILE}"
        set +a
    fi
fi
if [ -z "${RESTIC_REPOSITORY:-}" ] || [ -z "${RESTIC_PASSWORD_FILE:-}" ]; then
    echo "autq-backup: RESTIC_REPOSITORY / RESTIC_PASSWORD_FILE missing — paste ${ENV_FILE} (template: autq/env/backup.env.example)" >&2
    record failed unconfigured
    exit 1
fi

snapshot() {
    _db=$1
    _out=$2
    python3 - "${_db}" "${_out}" <<'PYEOF'
import sqlite3
import sys

src = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
dst = sqlite3.connect(sys.argv[2])
with dst:
    src.backup(dst)
src.close()
check = sqlite3.connect(sys.argv[2])
result = check.execute("PRAGMA integrity_check").fetchone()[0]
check.close()
if result != "ok":
    sys.exit(f"integrity_check: {result}")
PYEOF
}

record pending snapshotting
snapshot /var/lib/autq/autq.db "${SCRATCH}/autq-prod.db"
snapshot /var/lib/autq-staging/autq.db "${SCRATCH}/autq-staging.db"

# Identity state only — the scratch dir carries the two snapshots and
# nothing else, so no secret file can ride along.
record pending restic
restic backup "${SCRATCH}" --tag autq --tag identity-state --host autq
# Retention (AutQ §4.12: audit history ≥ 1 year): nightly 7, weekly 5,
# monthly 12. Enforced on every run, not by the schedule.
restic forget --keep-daily 7 --keep-weekly 5 --keep-monthly 12 --prune

record ok "$(date -Iseconds)"
echo "autq-backup: complete $(date -Iseconds)"
