#!/bin/sh
# rumaq/backup/rumaq-backup.sh — nightly encrypted PostgreSQL backup of the
# RumaQ v2 `rumaq` database (vps #57, V5). Installed by the vps applier at
# /usr/local/sbin/rumaq-backup; scheduled by rumaq-backup.timer (04:05 — clear
# of kajianq 03:15, kajianq-cron 03:17, and autq 03:40).
#
# Secret policy: only the PostgreSQL custom-format dump enters restic — never
# /etc/rumaq-app/*, .env files, or keys.
#
# Privilege drop: setpriv --reuid=postgres --regid=postgres --init-groups is
# used instead of su/runuser because it performs a direct uid/gid switch without
# PAM, netlink audit sockets, or setuid bits, so it works cleanly under
# systemd's NoNewPrivileges=yes, RestrictSUIDSGID=yes, and
# RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX. The shell opens the dump
# file as root inside the 0700 PrivateTmp scratch dir and streams pg_dump's
# stdout into it, so postgres never needs access to the scratch directory.
#
# Configuration arrives through the unit's optional EnvironmentFile (or a
# manual run sources ${RUMAQ_BACKUP_ENV:-/etc/rumaq-app/backup.env}). An
# unconfigured or CHANGE_ME run refuses loudly and records status=failed so
# ops/doctor.sh reports it instead of staying silent.

set -eu

ENV_FILE=${RUMAQ_BACKUP_ENV:-/etc/rumaq-app/backup.env}
STATUS=${RUMAQ_BACKUP_STATUS:-/var/lib/rumaq-ops/backup.status}
OPS_DIR=$(dirname "${STATUS}")
umask 022
mkdir -p "${OPS_DIR}"

# Write status atomically (temp + rename) at 0644 so ops/doctor.sh reads it
# unprivileged. status=pending lands before risky work; the EXIT trap only
# downgrades pending -> failed so an explicit failure reason is preserved.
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

SCRATCH=$(mktemp -d /tmp/rumaq-backup.XXXXXX)
# Register EXIT-only cleanup/downgrade immediately after mktemp -d; explicit
# signal traps convert HUP/INT/TERM to nonzero exits so POSIX /bin/sh actually
# aborts instead of deleting SCRATCH and continuing past the signal.
# shellcheck disable=SC2154  # rc IS assigned — $? inside the single-quoted trap
trap 'rc=$?; rm -rf "${SCRATCH}"; if [ "${rc}" -ne 0 ] && grep -q "^status=pending$" "${STATUS}" 2>/dev/null; then record failed "exit ${rc}"; fi' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

chmod 0700 "${SCRATCH}"
DUMP_FILE="${SCRATCH}/rumaq.dump"

record pending started

if [ -z "${RESTIC_REPOSITORY:-}" ] || [ -z "${RESTIC_PASSWORD_FILE:-}" ]; then
    if [ -r "${ENV_FILE}" ]; then
        set -a
        # shellcheck disable=SC1090  # operator-owned env file, path set above
        . "${ENV_FILE}"
        set +a
    fi
fi

if [ -z "${RESTIC_REPOSITORY:-}" ] || [ -z "${RESTIC_PASSWORD_FILE:-}" ]; then
    echo "rumaq-backup: RESTIC_REPOSITORY / RESTIC_PASSWORD_FILE missing — paste ${ENV_FILE} (template: rumaq/env/backup.env.example)" >&2
    record failed unconfigured
    exit 1
fi

case "${RESTIC_REPOSITORY}${RESTIC_PASSWORD_FILE}${AWS_ACCESS_KEY_ID:-}${AWS_SECRET_ACCESS_KEY:-}" in
    *CHANGE_ME*)
        echo "rumaq-backup: ${ENV_FILE} still contains CHANGE_ME placeholder values" >&2
        record failed unconfigured
        exit 1
        ;;
esac

if [ ! -f "${RESTIC_PASSWORD_FILE}" ] || [ ! -r "${RESTIC_PASSWORD_FILE}" ] || [ ! -s "${RESTIC_PASSWORD_FILE}" ]; then
    echo "rumaq-backup: RESTIC_PASSWORD_FILE missing, unreadable, or empty: ${RESTIC_PASSWORD_FILE}" >&2
    record failed missing_password_file
    exit 1
fi

record pending dumping
if [ -n "${PG_DUMP_CMD:-}" ]; then
    "${PG_DUMP_CMD}" --format=custom --no-owner --no-acl -d rumaq >"${DUMP_FILE}"
else
    setpriv --reuid=postgres --regid=postgres --init-groups -- \
        pg_dump --format=custom --no-owner --no-acl -d rumaq >"${DUMP_FILE}"
fi

if [ ! -s "${DUMP_FILE}" ]; then
    echo "rumaq-backup: pg_dump produced an empty archive" >&2
    record failed empty_dump
    exit 1
fi

record pending verifying
if ! pg_restore --list "${DUMP_FILE}" >/dev/null; then
    echo "rumaq-backup: pg_restore --list rejected the archive" >&2
    record failed invalid_dump
    exit 1
fi

# Dump only — the scratch dir contains rumaq.dump and nothing else.
record pending restic
restic backup "${SCRATCH}" --tag rumaq --tag postgres --host rumaq
# 30-day rolling retention (vps #57). Group by host,tags because SCRATCH is a
# unique mktemp -d path each night (default host,paths would never prune).
restic forget --host rumaq --tag rumaq --group-by host,tags --keep-daily 30 --prune

record ok "$(date -Iseconds)"
echo "rumaq-backup: complete $(date -Iseconds)"
