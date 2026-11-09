#!/usr/bin/env bash
# tests/verify-units.sh — CI's real check of every shipped systemd file.
#
# Each unit is verified against a private root holding only that file, so the
# verdict is about the repository's unit and not about the runner's other
# packages: a plain `systemd-analyze verify` loads the host dependency graph and
# reports unrelated units' warnings. Parse warnings are promoted to failures for
# the same reason the applier promotes them — some systemd versions print a
# malformed directive and still exit 0.
#
# The defect list must stay in step with validate_systemd() in bin/apply.

set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# One definition of the defect patterns, shared with the applier's validator.
# shellcheck source=bin/lib.sh
. "${REPO}/bin/lib.sh"
failed=0
checked=0

for unit in "${REPO}"/*/systemd/*; do
    [ -f "${unit}" ] || continue
    name="$(basename "${unit}")"
    root="$(mktemp -d "${TMPDIR:-/tmp}/vps-unit.XXXXXX")"
    mkdir -p "${root}/etc/systemd/system"
    # Gunbatte's unit is a template rendered from /etc/gunbatte/proxy.env. The
    # gate verifies the file the applier would install, so substitute the same
    # kinds of values here; anything left is a placeholder the applier would
    # have refused.
    case "${name}" in
        gunbatte.service)
            sed -e 's|__GUNBATTE_USER__|kajianq-deploy|g' \
                -e 's|__GUNBATTE_DIR__|/home/kajianq-deploy/gunbatte|g' \
                -e 's|__GUNBATTE_GAME_HOST__|play.gunbatte.example.org|g' \
                -e 's|__GUNBATTE_PORT__|8321|g' \
                "${unit}" >"${root}/etc/systemd/system/${name}"
            ;;
        *)
            cp -- "${unit}" "${root}/etc/systemd/system/${name}"
            ;;
    esac
    out="$(systemd-analyze verify --root="${root}" "${name}" 2>&1 || true)"
    rm -rf "${root}"
    checked=$((checked + 1))
    if printf '%s' "${out}" | grep -qiE "${SYSTEMD_DEFECT_RE}"; then
        printf 'verify-units: %s: %s\n' "${name}" "${out}" >&2
        failed=1
    fi
done

[ "${checked}" -gt 0 ] || {
    printf 'verify-units: no unit files found\n' >&2
    exit 1
}

# --- the nightly oneshot bounds its activation -----------------------------
# Type=oneshot disables systemd's start timeout by default (infinity): a hung
# store fetch keeps the unit "activating", and the timer — in `running` until
# the triggered job ends — has no next elapse, so the schedule is parked and
# later runs are skipped (issue #23: a 12 h activation). The ceiling sits above
# the app's worst-case clean run (its RUN_DEADLINE_MS 90 min plus the 30 min
# post-deadline headroom = 120 min) and below the 24 h interval. The timer keys
# are pinned too: re-arming after a timeout is the timer's own behaviour, so
# this change must not alter the schedule.
checks=0
# require_unit_line <file> <exact line> — the file carries this directive
# verbatim; a comment that mentions the key does not satisfy the guard.
require_unit_line() {
    local file="$1" line="$2"
    if [ -f "${file}" ] && grep -qxF -- "${line}" "${file}"; then
        checks=$((checks + 1))
    else
        printf 'verify-units: %s: missing [%s]\n' "${file#"${REPO}"/}" "${line}" >&2
        failed=1
    fi
}

nightly="${REPO}/rumaq/systemd/rumaq-scraper.service"
nightly_timer="${REPO}/rumaq/systemd/rumaq-scraper.timer"
require_unit_line "${nightly}" 'Type=oneshot'
require_unit_line "${nightly}" 'TimeoutStartSec=150min'
require_unit_line "${nightly}" 'TimeoutStopSec=60s'
require_unit_line "${nightly_timer}" 'OnCalendar=*-*-* 13:00:00 UTC'
require_unit_line "${nightly_timer}" 'Persistent=true'
# The flock wrapper is the cross-process serialisation between the nightly and
# the Scrape Now agent; the timeout must not replace it with a systemd lock.
if grep -qF -- 'ExecStart=/usr/bin/flock -n /var/lib/rumaq-scraper/run.lock' "${nightly}"; then
    checks=$((checks + 1))
else
    printf 'verify-units: %s: the flock -n wrapper is missing from ExecStart\n' \
        "${nightly#"${REPO}"/}" >&2
    failed=1
fi

[ "${failed}" -eq 0 ] || exit 1
printf 'verify-units: OK (%d files, %d assertions)\n' "${checked}" "${checks}"
