#!/bin/sh
# rumaq/backup/rumaq-restore.sh — restore a RumaQ v2 restic snapshot into a
# SCRATCH PostgreSQL database (vps #57, V5). Installed by the vps applier at
# /usr/local/sbin/rumaq-restore.
#
# Safety: hard-refuses (exit 2) empty, unparseable, non-postgres, or CHANGE_ME
# targets, any database named `rumaq` (regardless of case, percent-encoding,
# trailing slash, or ?dbname= query parameter), and any target URL or database
# name matching RUMAQ_DATABASE_URL / RUMAQ_MIGRATOR_DATABASE_URL in the live
# web-api env file. Never prints credentials or full URLs in error messages.

set -eu

ENV_FILE=${RUMAQ_BACKUP_ENV:-/etc/rumaq-app/backup.env}
WEB_API_ENV=${RUMAQ_WEB_API_ENV:-/etc/rumaq-app/web-api.env}
MIGRATE_ENV=${RUMAQ_MIGRATE_ENV:-/etc/rumaq-app/migrate.env}
SNAPSHOT=latest
TARGET_URL_ARG=""
HAS_TARGET_URL_ARG=0

usage() {
    cat <<'EOF'
Usage: rumaq-restore [--snapshot=<id>] [--target-url=<postgres-url>]

Restores a RumaQ v2 restic backup snapshot into a SCRATCH PostgreSQL database.
Defaults: --snapshot=latest, --target-url=$RESTORE_TARGET_URL from backup.env.
Refuses the live `rumaq` database and any target matching web-api.env (exit 2).
EOF
}

for arg in "$@"; do
    case "${arg}" in
        --snapshot=*)
            SNAPSHOT=${arg#--snapshot=}
            ;;
        --target-url=*)
            TARGET_URL_ARG=${arg#--target-url=}
            HAS_TARGET_URL_ARG=1
            ;;
        --help | -h)
            usage
            exit 0
            ;;
        *)
            echo "rumaq-restore: unknown argument: ${arg}" >&2
            usage >&2
            exit 2
            ;;
    esac
done

case "${SNAPSHOT}" in
    '' | -* | *[[:space:]]*)
        echo "rumaq-restore: invalid --snapshot value" >&2
        exit 2
        ;;
esac

if [ -z "${RESTIC_REPOSITORY:-}" ] || [ -z "${RESTIC_PASSWORD_FILE:-}" ] || { [ "${HAS_TARGET_URL_ARG}" -eq 0 ] && [ -z "${RESTORE_TARGET_URL:-}" ]; }; then
    if [ -r "${ENV_FILE}" ]; then
        set -a
        # shellcheck disable=SC1090  # operator-owned env file, path set above
        . "${ENV_FILE}"
        set +a
    fi
fi

if [ "${HAS_TARGET_URL_ARG}" -eq 1 ]; then
    TARGET_URL=${TARGET_URL_ARG}
else
    TARGET_URL=${RESTORE_TARGET_URL:-}
fi

# Hard live-database refusal (exit 2). Run before restic so unsafe targets
# always exit 2 cleanly without touching the repository or printing secrets.
RUMAQ_RESTORE_TARGET_URL="${TARGET_URL}" \
RUMAQ_RESTORE_WEB_API_ENV="${WEB_API_ENV}" \
RUMAQ_RESTORE_MIGRATE_ENV="${MIGRATE_ENV}" \
python3 - <<'PYEOF'
import os
import sys
from urllib.parse import parse_qs, unquote, urlparse


FORBIDDEN_QUERY_PARAMS = ("dbname", "database", "service", "servicefile")


def refuse(msg: str) -> None:
    print(f"rumaq-restore: REFUSED — {msg}", file=sys.stderr)
    sys.exit(2)


def parse_pg_target(raw: str, label: str):
    if not raw or not raw.strip():
        refuse(f"{label} is empty")
    raw = raw.strip()
    if any(ch.isspace() or ord(ch) < 0x20 for ch in raw):
        refuse(f"{label} contains whitespace or control characters")
    try:
        parsed = urlparse(raw)
    except Exception:
        refuse(f"{label} is unparseable")

    scheme = parsed.scheme.lower()
    if scheme not in ("postgres", "postgresql"):
        refuse(f"{label} must use postgres:// or postgresql:// scheme")

    # Decode percent-encoding and reject ambiguous multi-segment paths.
    raw_path = unquote(parsed.path or "")
    stripped = raw_path.strip("/")
    db_names = set()
    if stripped:
        if "/" in stripped:
            refuse(f"{label} has ambiguous database path")
        db_names.add(stripped.lower())

    # Reject libpq query parameters that override database or target service.
    for key in parse_qs(parsed.query, keep_blank_values=True):
        if key.lower() in FORBIDDEN_QUERY_PARAMS:
            refuse(f"{label} must not specify query parameter '{key.lower()}'")

    if not db_names:
        refuse(f"{label} has no database name")

    # Normalize endpoint without credentials for URL equality comparison.
    try:
        port = parsed.port
    except ValueError:
        refuse(f"{label} has invalid port")
    host = (parsed.hostname or "").lower()
    if port is None:
        port = 5432
    canonical = (host, port, frozenset(db_names))
    return raw, db_names, canonical


def read_live_urls(env_paths):
    urls = []
    for env_path in env_paths:
        if not env_path or not os.path.isfile(env_path):
            continue
        try:
            with open(env_path, "r", encoding="utf-8") as fh:
                for line in fh:
                    line = line.strip()
                    if not line or line.startswith("#") or "=" not in line:
                        continue
                    k, v = line.split("=", 1)
                    k = k.strip()
                    if k not in ("RUMAQ_DATABASE_URL", "RUMAQ_MIGRATOR_DATABASE_URL"):
                        continue
                    v = v.strip()
                    if len(v) >= 2 and v[0] == v[-1] and v[0] in ("'", '"'):
                        v = v[1:-1]
                    if v:
                        urls.append((k, v))
        except OSError:
            continue
    return urls


target_raw = os.environ.get("RUMAQ_RESTORE_TARGET_URL", "")
if not target_raw.strip():
    refuse("target URL is empty")
if "CHANGE_ME" in target_raw.upper():
    refuse("target URL still contains CHANGE_ME placeholder")

target_norm, target_dbs, target_canon = parse_pg_target(target_raw, "target URL")

if "rumaq" in target_dbs:
    refuse("target database must not be live database 'rumaq'")

live_envs = [
    os.environ.get("RUMAQ_RESTORE_WEB_API_ENV", ""),
    os.environ.get("RUMAQ_RESTORE_MIGRATE_ENV", ""),
]
for key, live_url in read_live_urls(live_envs):
    try:
        parsed_live = urlparse(live_url.strip())
    except Exception:
        continue
    if parsed_live.scheme.lower() not in ("postgres", "postgresql"):
        continue
    live_dbs = set()
    live_stripped = unquote(parsed_live.path or "").strip("/")
    if live_stripped and "/" not in live_stripped:
        live_dbs.add(live_stripped.lower())
    for qk, qvals in parse_qs(parsed_live.query, keep_blank_values=True).items():
        if qk.lower() in ("dbname", "database"):
            for qv in qvals:
                d = unquote(qv).strip().lower()
                if d:
                    live_dbs.add(d)
    if target_norm == live_url.strip():
        refuse(f"target URL matches {key} in live env")
    if target_dbs & live_dbs:
        refuse(f"target database name matches {key} in live env")
    try:
        lport = parsed_live.port or 5432
    except ValueError:
        lport = 5432
    lhost = (parsed_live.hostname or "").lower()
    if (lhost, lport, frozenset(live_dbs)) == target_canon:
        refuse(f"target endpoint and database match {key} in live env")
PYEOF

if [ -z "${RESTIC_REPOSITORY:-}" ] || [ -z "${RESTIC_PASSWORD_FILE:-}" ]; then
    echo "rumaq-restore: RESTIC_REPOSITORY / RESTIC_PASSWORD_FILE missing — configure ${ENV_FILE}" >&2
    exit 1
fi

case "${RESTIC_REPOSITORY}${RESTIC_PASSWORD_FILE}${AWS_ACCESS_KEY_ID:-}${AWS_SECRET_ACCESS_KEY:-}" in
    *CHANGE_ME*)
        echo "rumaq-restore: ${ENV_FILE} still contains CHANGE_ME placeholder values" >&2
        exit 1
        ;;
esac

if [ ! -f "${RESTIC_PASSWORD_FILE}" ] || [ ! -r "${RESTIC_PASSWORD_FILE}" ] || [ ! -s "${RESTIC_PASSWORD_FILE}" ]; then
    echo "rumaq-restore: RESTIC_PASSWORD_FILE missing, unreadable, or empty: ${RESTIC_PASSWORD_FILE}" >&2
    exit 1
fi

SCRATCH=$(mktemp -d /tmp/rumaq-restore.XXXXXX)
trap 'rm -rf "${SCRATCH}"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
chmod 0700 "${SCRATCH}"

restic restore "${SNAPSHOT}" --tag rumaq --target "${SCRATCH}"

DUMP_LIST="${SCRATCH}/.dump-list"
find "${SCRATCH}" -type f -name 'rumaq.dump' >"${DUMP_LIST}"
DUMP_COUNT=$(wc -l <"${DUMP_LIST}" | tr -d ' ')
if [ "${DUMP_COUNT}" -ne 1 ]; then
    echo "rumaq-restore: expected exactly 1 rumaq.dump in snapshot, found ${DUMP_COUNT}" >&2
    exit 1
fi
DUMP_FILE=$(cat "${DUMP_LIST}")

unset PGDATABASE PGSERVICE PGSERVICEFILE
pg_restore --clean --if-exists --no-owner --no-acl --exit-on-error --dbname="${TARGET_URL}" "${DUMP_FILE}"
echo "rumaq-restore: complete (snapshot=${SNAPSHOT})"
