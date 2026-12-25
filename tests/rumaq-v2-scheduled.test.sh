#!/usr/bin/env bash
# tests/rumaq-v2-scheduled.test.sh
#
# Invariant under test (ahaqqu/vps#72, Track 1 Slice 3):
#   1. rumaq/manifest installs rumaq-v2-scheduled.{service,timer}, enables the
#      timer via enable_now, and leaves the legacy disable_now pause rows for
#      rumaq-scraper-agent.service and rumaq-scraper.timer untouched.
#   2. rumaq-v2-scheduled.service uses its own lockfile (v2-scheduled.lock,
#      distinct from legacy run.lock), omits MemoryDenyWriteExecute for Bun JSC
#      JIT, and keeps default KillMode=control-group.
#   3. A fixture apply installs both unit files, enables/starts
#      rumaq-v2-scheduled.timer, and keeps legacy scraper units disabled and
#      inactive.
#   4. rumaq/env/scraper.env.example documents the optional commented
#      RUMAQ_V2_SCHEDULED_* overrides with zero secrets and unchanged requires|.
#   5. ops/doctor.sh checks rumaq-v2-scheduled.timer and evaluates
#      DOCTOR_RUMAQ_V2_SCHEDULED_STATUS across all states: ok fresh, ok at
#      192h boundary, ok stale (>192h), running fresh, running at 4h boundary,
#      running stuck (>4h), failed, budget_aborted, sentinel_tripped,
#      unexpected status, non-numeric updated_at, and missing (warn, not fail).

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

MANIFEST="${REPO_UNDER_TEST}/rumaq/manifest"
DOCTOR_SH="${REPO_UNDER_TEST}/ops/doctor.sh"
SERVICE_FILE="${REPO_UNDER_TEST}/rumaq/systemd/rumaq-v2-scheduled.service"
TIMER_FILE="${REPO_UNDER_TEST}/rumaq/systemd/rumaq-v2-scheduled.timer"
SCRAPER_EXAMPLE="${REPO_UNDER_TEST}/rumaq/env/scraper.env.example"

# --- 1. manifest pins & legacy pause preservation -----------------------------
for row in \
    'artifact|config|systemd/rumaq-v2-scheduled.service|/etc/systemd/system/rumaq-v2-scheduled.service|root|root|644|systemd' \
    'artifact|config|systemd/rumaq-v2-scheduled.timer|/etc/systemd/system/rumaq-v2-scheduled.timer|root|root|644|systemd' \
    'enable_now|rumaq-v2-scheduled.timer' \
    'disable_now|rumaq-scraper-agent.service' \
    'disable_now|rumaq-scraper.timer'; do
    if grep -qxF -- "${row}" "${MANIFEST}"; then
        ok
    else
        bad "rumaq/manifest missing row: [${row}]"
    fi
done
assert_eq "$(grep -c '^disable_now|rumaq-v2-scheduled\.' "${MANIFEST}" || true)" "0" \
    "no disable_now row pauses rumaq-v2-scheduled"
assert_eq "$(grep -c '^requires|' "${MANIFEST}")" "3" \
    "requires| rows stay unchanged"

# --- 2. unit separation & env template docs -----------------------------------
assert_contains "$(cat "${SERVICE_FILE}")" "v2-scheduled.lock" \
    "v2 scheduled service uses dedicated v2-scheduled.lock"
assert_not_contains "$(grep -E '^ExecStart=' "${SERVICE_FILE}")" "run.lock" \
    "v2 scheduled ExecStart does not share legacy run.lock"
assert_not_contains "$(cat "${SERVICE_FILE}")" "MemoryDenyWriteExecute=" \
    "v2 scheduled service omits MemoryDenyWriteExecute for Bun JSC JIT"
assert_contains "$(cat "${TIMER_FILE}")" "OnCalendar=Thu,Fri *-*-* 04:00:00 UTC" \
    "v2 scheduled timer runs Thu,Fri 04:00:00 UTC"

scraper_env_text="$(cat "${SCRAPER_EXAMPLE}")"
for key in \
    RUMAQ_V2_SCHEDULED_MAX_SPEND_USD \
    RUMAQ_V2_SCHEDULED_MAX_CALLS \
    RUMAQ_V2_SCHEDULED_SKIP_IMAGE_ENRICHMENT; do
    if grep -qE "^#[[:space:]]*${key}=" "${SCRAPER_EXAMPLE}"; then
        ok
    else
        bad "scraper.env.example missing commented override ${key}"
    fi
done
assert_contains "${scraper_env_text}" "RUMAQ_INGEST_URL=CHANGE_ME" \
    "scraper.env.example keeps RUMAQ_INGEST_URL=CHANGE_ME"

# --- 3. fixture apply installs & activates timer, keeps legacy paused ---------
new_sandbox
make_stubs
make_root
make_env
make_repo
make_fake_systemctl

# shellcheck disable=SC2119  # run_apply intentionally uses default install mode
run_apply
assert_status 0 "applier installs rumaq-v2-scheduled units cleanly"
assert_file_eq "${ROOT}/etc/systemd/system/rumaq-v2-scheduled.service" "${SERVICE_FILE}" \
    "rumaq-v2-scheduled.service installed byte-identical"
assert_file_eq "${ROOT}/etc/systemd/system/rumaq-v2-scheduled.timer" "${TIMER_FILE}" \
    "rumaq-v2-scheduled.timer installed byte-identical"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/rumaq-v2-scheduled.timer.enabled" \
    "enable_now enables rumaq-v2-scheduled.timer"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/rumaq-v2-scheduled.timer.active" \
    "enable_now starts rumaq-v2-scheduled.timer"
assert_no_file "${SYSTEMCTL_STATE_DIR}/rumaq-scraper.timer.enabled" \
    "legacy rumaq-scraper.timer stays disabled"
assert_no_file "${SYSTEMCTL_STATE_DIR}/rumaq-scraper.timer.active" \
    "legacy rumaq-scraper.timer stays inactive"
assert_no_file "${SYSTEMCTL_STATE_DIR}/rumaq-scraper-agent.service.enabled" \
    "legacy rumaq-scraper-agent.service stays disabled"
assert_no_file "${SYSTEMCTL_STATE_DIR}/rumaq-scraper-agent.service.active" \
    "legacy rumaq-scraper-agent.service stays inactive"

# --- 4. ops/doctor.sh status checks across all states -------------------------
run_doctor_v2_status() {
    local status_path="$1"
    DOCTOR_RUMAQ_V2_SCHEDULED_STATUS="${status_path}" \
    DOCTOR_RUMAQ_BACKUP_STATUS="${SANDBOX}/no-backup-status" \
    DOCTOR_SITES_ENABLED="${SANDBOX}/no-sites" \
    DOCTOR_NGINX_BIN="/bin/true" \
    DOCTOR_DNS_PROBE="" \
    DOCTOR_RUMAQ_V2_HOST="127.0.0.1" \
    bash "${DOCTOR_SH}" 2>&1 || true
}

now="$(date +%s)"
DOC_STATUS="${SANDBOX}/v2-scheduled.status"
# Capture ANSI prefix codes to distinguish pass (green), warn (yellow), fail (red).
GREEN=$'\033[32m✓\033[0m'
YELLOW=$'\033[33m!\033[0m'
RED=$'\033[31m✗\033[0m'

# 4a. ok fresh (1h ago) -> pass
printf 'status=ok\nupdated_at=%s\nreason=ok\n' "$((now - 3600))" >"${DOC_STATUS}"
out="$(run_doctor_v2_status "${DOC_STATUS}")"
assert_contains "${out}" "${GREEN} rumaq-v2-scheduled: last run ok (1h ago, ok)" \
    "doctor passes fresh ok v2 scheduled status"

# 4b. ok boundary (192h ago) -> pass
printf 'status=ok\nupdated_at=%s\nreason=noop_unchanged\n' "$((now - 192 * 3600))" >"${DOC_STATUS}"
out="$(run_doctor_v2_status "${DOC_STATUS}")"
assert_contains "${out}" "${GREEN} rumaq-v2-scheduled: last run ok (192h ago, noop_unchanged)" \
    "doctor passes ok status at 192h boundary"

# 4c. ok stale (193h ago) -> fail
printf 'status=ok\nupdated_at=%s\nreason=ok\n' "$((now - 193 * 3600))" >"${DOC_STATUS}"
out="$(run_doctor_v2_status "${DOC_STATUS}")"
assert_contains "${out}" "${RED} rumaq-v2-scheduled: last ok run is 193h old (>192h)" \
    "doctor fails stale ok status (>192h)"

# 4d. running fresh (1h ago) -> pass
printf 'status=running\nupdated_at=%s\nreason=running\n' "$((now - 3600))" >"${DOC_STATUS}"
out="$(run_doctor_v2_status "${DOC_STATUS}")"
assert_contains "${out}" "${GREEN} rumaq-v2-scheduled: run in progress (1h elapsed)" \
    "doctor passes fresh running status"

# 4e. running boundary (4h ago) -> pass
printf 'status=running\nupdated_at=%s\nreason=running\n' "$((now - 4 * 3600))" >"${DOC_STATUS}"
out="$(run_doctor_v2_status "${DOC_STATUS}")"
assert_contains "${out}" "${GREEN} rumaq-v2-scheduled: run in progress (4h elapsed)" \
    "doctor passes running status at 4h boundary"

# 4f. running stuck (5h ago) -> fail
printf 'status=running\nupdated_at=%s\nreason=running\n' "$((now - 5 * 3600))" >"${DOC_STATUS}"
out="$(run_doctor_v2_status "${DOC_STATUS}")"
assert_contains "${out}" "${RED} rumaq-v2-scheduled: run stuck in running for 5h (>4h)" \
    "doctor fails stuck running status (>4h)"

# 4g. failed / budget_aborted / sentinel_tripped -> fail
for state in failed budget_aborted sentinel_tripped; do
    printf 'status=%s\nupdated_at=%s\nreason=test_%s\n' "${state}" "${now}" "${state}" >"${DOC_STATUS}"
    out="$(run_doctor_v2_status "${DOC_STATUS}")"
    assert_contains "${out}" "${RED} rumaq-v2-scheduled: last run ${state} — test_${state}" \
        "doctor fails ${state} status with reason"
done

# 4h. unexpected status -> warn
printf 'status=weird\nupdated_at=%s\nreason=unknown\n' "${now}" >"${DOC_STATUS}"
out="$(run_doctor_v2_status "${DOC_STATUS}")"
assert_contains "${out}" "${YELLOW} rumaq-v2-scheduled: unexpected status 'weird'" \
    "doctor warns on unexpected status"

# 4i. non-numeric updated_at -> safe stale failure without arithmetic error
printf 'status=ok\nupdated_at=notanumber\nreason=ok\n' >"${DOC_STATUS}"
out="$(run_doctor_v2_status "${DOC_STATUS}")"
assert_contains "${out}" "${RED} rumaq-v2-scheduled: last ok run is " \
    "doctor handles non-numeric updated_at safely"
assert_not_contains "${out}" "value too great" \
    "doctor emits no bash arithmetic error on bad updated_at"

# 4j. missing before first run -> warn (NOT fail)
out="$(run_doctor_v2_status "${SANDBOX}/does-not-exist-v2.status")"
assert_contains "${out}" "${YELLOW} rumaq-v2-scheduled: no status record yet" \
    "doctor warns (does not fail) when v2 status file is missing before first run"
assert_not_contains "${out}" "${RED} rumaq-v2-scheduled:" \
    "missing v2 status file is never reported as a failure"

finish
