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
# The verdict itself is the applier's, not a second copy: bin/lib/systemd.sh
# owns the defect patterns and the residual/tolerance rules (a command a later
# install provides, an allowlisted host binary, a manifest's `deploy_exec`).
# This gate parses the same committed manifests for those forward references, so
# a unit cannot be CI-green here and refused by `bin/apply` on the box (issue
# #30). The controls at the end keep the filter from degrading to "accept
# everything" or "accept nothing".

set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The defect patterns, the tolerance model and the manifest parser, shared with
# the applier.
# shellcheck source=bin/lib.sh
. "${REPO}/bin/lib.sh"

git -C "${REPO}" rev-parse --verify -q HEAD >/dev/null ||
    { printf 'verify-units: %s is not a git checkout with a commit\n' "${REPO}" >&2; exit 1; }
parse_manifests "${REPO}" "$(git -C "${REPO}" rev-parse HEAD)" apply

failed=0
checked=0

# verify_one <source> <name> — judge one unit exactly as bin/apply does, in a
# private seeded root. The caller owns the source file and the unit name; the
# gunbatte template is rendered here because the applier installs the rendered
# file, and an unrendered placeholder is not what the box would see. Prints the
# verdict on failure and returns 1.
verify_one() {
    local source="$1" name="$2" root status=0 out residual
    root="$(mktemp -d "${TMPDIR:-/tmp}/vps-unit.XXXXXX")"
    mkdir -p "${root}/etc/systemd/system"
    seed_systemd_root "${root}"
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
                "${source}" >"${root}/etc/systemd/system/${name}"
            ;;
        *)
            cp -- "${source}" "${root}/etc/systemd/system/${name}"
            ;;
    esac
    # The candidate is judged before its transaction is installed, exactly as
    # bin/apply judges it: the manifest destinations resolve under this root
    # and are tolerated, a skip is what the applier would skip too.
    systemd_tolerance_root "${root}"
    out="$(systemd-analyze verify --root="${root}" "${name}" 2>&1)" || status=$?
    if systemd_output_is_defective "${out}"; then
        printf 'verify-units: %s: %s\n' "${name}" "${out}" >&2
        rm -rf "${root}"
        return 1
    fi
    residual="$(systemd_residual_defects "${out}")"
    rm -rf "${root}"
    if [ "${status}" -ne 0 ] && [ -n "${residual}" ]; then
        printf 'verify-units: %s: systemd-analyze verify failed: %s\n' "${name}" "${residual}" >&2
        return 1
    fi
    return 0
}

for unit in "${REPO}"/*/systemd/*; do
    [ -f "${unit}" ] || continue
    checked=$((checked + 1))
    verify_one "${unit}" "$(basename "${unit}")" || failed=1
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
agent="${REPO}/rumaq/systemd/rumaq-scraper-agent.service"
selfcheck="${REPO}/rumaq/systemd/rumaq-scraper-selfcheck.service"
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

# --- the pipeline units carry the tightened memory pair ---------------------
# Owner decision: the nightly's last three peaks were 546.8, 602.8 and
# 575.9 MB, so MemoryHigh=900M throttles at ≈1.7× the observed peak and
# MemoryMax=1.2G is the kill backstop. The 2G ceiling existed only for the
# one-off cold embedding-cache migration (issue #25); that cache is a compact
# v2 binary now, and a 3.9 GiB box with no swap cannot afford 3.5× headroom.
# Exactly one assignment per key is required because systemd resolves a repeat
# last-wins: an appended larger ceiling would win while the pinned line still
# reads correct.
require_directive() {
    local file="$1" key="$2" value="$3"
    local count found
    count="$(grep -cE "^[[:space:]]*${key}[[:space:]]*=" "${file}" 2>/dev/null || true)"
    count="${count:-0}"
    found="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "${file}" 2>/dev/null |
        sed -E "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*//; s/[[:space:]]+$//" |
        head -1 || true)"
    if [ "${count}" -eq 1 ] && [ "${found}" = "${value}" ]; then
        checks=$((checks + 1))
    else
        printf 'verify-units: %s: expected exactly one [%s=%s], found %s match(es), first [%s]\n' \
            "${file#"${REPO}"/}" "${key}" "${value}" "${count}" "${found}" >&2
        failed=1
    fi
}

# The 1G cap from issue #25 is the known-bad ceiling: it OOM-killed a run and
# must not return on any rumaq unit.
reject_one_gig() {
    local file="$1"
    if grep -qx 'MemoryMax=1G' "${file}"; then
        printf 'verify-units: %s: the 1G ceiling from issue #25 is still present\n' \
            "${file#"${REPO}"/}" >&2
        failed=1
    else
        checks=$((checks + 1))
    fi
}

for unit in "${nightly}" "${agent}"; do
    require_directive "${unit}" 'MemoryHigh' '900M'
    require_directive "${unit}" 'MemoryMax' '1.2G'
    reject_one_gig "${unit}"
done
# The self-check is a deploy gate, not the pipeline run: it keeps the looser
# pair so the gate cannot fail below the run it proves (the owner tightened
# only the two pipeline units).
require_directive "${selfcheck}" 'MemoryHigh' '1536M'
require_directive "${selfcheck}" 'MemoryMax' '2G'
reject_one_gig "${selfcheck}"

# --- the agent spares its detached run; the oneshots must not --------------
# RumaQ-pipeline #76 spawns the scrape run detached (its own session) and it
# reports its own finish, so it has to outlive an agent restart. systemd's
# default KillMode=control-group SIGTERMs every pid in the unit's cgroup on a
# restart, and a detached process leaves the process group, not the cgroup —
# without this line every deploy kills the run in flight and loses the work,
# which is the whole point of the pipeline change. The two oneshots are the
# opposite case: systemd owns their whole tree (the nightly's 150 min ceiling
# and both units' stop), so `process`/`none` there would orphan the browser
# children and let the run outlive the only bound on it.
require_unit_line "${agent}" 'KillMode=process'
for unit in "${nightly}" "${selfcheck}"; do
    if grep -qxE 'KillMode=(process|none)' "${unit}"; then
        printf 'verify-units: %s: only the agent may spare descendants\n' \
            "${unit#"${REPO}"/}" >&2
        failed=1
    else
        checks=$((checks + 1))
    fi
done

# --- the v2 weekly scheduled runner bounds resources, lock, and schedule -----
v2_sched="${REPO}/rumaq/systemd/rumaq-v2-scheduled.service"
v2_sched_timer="${REPO}/rumaq/systemd/rumaq-v2-scheduled.timer"
require_unit_line "${v2_sched}" 'Type=oneshot'
require_unit_line "${v2_sched}" 'User=rumaq-scraper'
require_unit_line "${v2_sched}" 'Group=rumaq-scraper'
require_unit_line "${v2_sched}" 'WorkingDirectory=/var/lib/rumaq-scraper'
require_unit_line "${v2_sched}" 'EnvironmentFile=/etc/rumaq/scraper.env'
require_unit_line "${v2_sched}" 'TimeoutStartSec=180min'
require_unit_line "${v2_sched}" 'TimeoutStopSec=60s'
require_unit_line "${v2_sched}" 'CPUQuota=100%'
require_unit_line "${v2_sched}" 'UMask=0022'
require_unit_line "${v2_sched}" 'RestrictSUIDSGID=yes'
require_unit_line "${v2_sched}" 'ReadWritePaths=/var/lib/rumaq-scraper'
require_unit_line "${v2_sched}" 'NoNewPrivileges=yes'
require_unit_line "${v2_sched}" 'PrivateTmp=yes'
require_unit_line "${v2_sched}" 'PrivateDevices=yes'
require_unit_line "${v2_sched}" 'ProtectSystem=strict'
require_unit_line "${v2_sched}" 'ProtectHome=yes'
require_unit_line "${v2_sched}" 'ProtectKernelTunables=yes'
require_unit_line "${v2_sched}" 'ProtectKernelModules=yes'
require_unit_line "${v2_sched}" 'ProtectControlGroups=yes'
require_unit_line "${v2_sched}" 'RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX'
require_unit_line "${v2_sched}" 'RestrictNamespaces=yes'
require_unit_line "${v2_sched}" 'LockPersonality=yes'
require_directive "${v2_sched}" 'MemoryHigh' '512M'
require_directive "${v2_sched}" 'MemoryMax' '768M'
reject_one_gig "${v2_sched}"
if grep -qxE 'KillMode=(process|none)' "${v2_sched}"; then
    printf 'verify-units: %s: v2 scheduled oneshot must keep default KillMode=control-group\n' \
        "${v2_sched#"${REPO}"/}" >&2
    failed=1
else
    checks=$((checks + 1))
fi
if grep -qE '^[[:space:]]*MemoryDenyWriteExecute[[:space:]]*=' "${v2_sched}"; then
    printf 'verify-units: %s: MemoryDenyWriteExecute must be omitted for Bun JSC JIT\n' \
        "${v2_sched#"${REPO}"/}" >&2
    failed=1
else
    checks=$((checks + 1))
fi
if grep -qF -- 'ExecStart=/usr/bin/flock -n /var/lib/rumaq-scraper/v2-scheduled.lock /usr/bin/bun /srv/rumaq-scraper/dist/index.js scheduled-run --store=superindo-jabodetabek-palembang --state-dir=/var/lib/rumaq-scraper --status-file=/var/lib/rumaq-scraper/v2-scheduled.status --confirm-paid --max-spend-usd=3.50 --skip-image-enrichment --service-tier=flex' "${v2_sched}"; then
    checks=$((checks + 1))
else
    printf 'verify-units: %s: expected v2 scheduled ExecStart line is missing\n' \
        "${v2_sched#"${REPO}"/}" >&2
    failed=1
fi
require_unit_line "${v2_sched_timer}" 'OnCalendar=Thu,Fri *-*-* 04:00:00 UTC'
require_unit_line "${v2_sched_timer}" 'RandomizedDelaySec=5min'
require_unit_line "${v2_sched_timer}" 'Persistent=true'
require_unit_line "${v2_sched_timer}" 'Unit=rumaq-v2-scheduled.service'
require_unit_line "${v2_sched_timer}" 'WantedBy=timers.target'

# --- the tolerance filter is exercised, not assumed ------------------------
# A residual filter that accepted everything would make the loop above pass on
# any broken ExecStart; one that accepted nothing would reject the allowlisted
# host binaries every unit legitimately names. Both controls run the same
# functions the loop does. The negative control is the one from issue #30: a
# command no row installs and no allowlist carries must be reported.
control_root="$(mktemp -d "${TMPDIR:-/tmp}/vps-unit-control.XXXXXX")"
mkdir -p "${control_root}/etc/systemd/system"
seed_systemd_root "${control_root}"
systemd_tolerance_root "${control_root}"
printf '[Unit]\nDescription=verify-units positive control (allowlisted host binary)\n[Service]\nType=oneshot\nExecStart=/usr/bin/flock -n /tmp/vps-verify-units.lock /bin/true\n' \
    >"${control_root}/etc/systemd/system/vps-verify-units-tolerated.service"
printf '[Unit]\nDescription=verify-units negative control (installed by no row)\n[Service]\nType=oneshot\nExecStart=/usr/local/bin/vps-verify-units-not-a-real-binary\n' \
    >"${control_root}/etc/systemd/system/vps-verify-units-not-installed.service"

tolerated_out="$(systemd-analyze verify --root="${control_root}" vps-verify-units-tolerated.service 2>&1 || true)"
tolerated_residual="$(systemd_residual_defects "${tolerated_out}")"
if [ -z "${tolerated_residual}" ]; then
    checks=$((checks + 1))
else
    printf 'verify-units: an allowlisted host binary was not tolerated: %s\n' \
        "${tolerated_residual}" >&2
    failed=1
fi

not_installed_out="$(systemd-analyze verify --root="${control_root}" vps-verify-units-not-installed.service 2>&1 || true)"
not_installed_residual="$(systemd_residual_defects "${not_installed_out}")"
case "${not_installed_residual}" in
    *"Command /usr/local/bin/vps-verify-units-not-a-real-binary is not executable"*)
        checks=$((checks + 1))
        ;;
    *)
        printf 'verify-units: a command outside every tolerance class was not reported\n' >&2
        failed=1
        ;;
esac
rm -rf "${control_root}"

[ "${failed}" -eq 0 ] || exit 1
printf 'verify-units: OK (%d files, %d assertions)\n' "${checked}" "${checks}"
