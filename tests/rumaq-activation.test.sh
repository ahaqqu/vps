#!/usr/bin/env bash
# tests/rumaq-activation.test.sh
#
# Invariant under test (vps #56, the activation): the manifest enables and
# starts both v2 app units, gates the three operator-owned env files, and
# requires both database URLs; the doctor names the v2 app units and their
# loopback listener. The fixture half proves the guard is real: a CHANGE_ME in
# either required URL refuses the pass, bin/plan renders with all three
# declared examples (the application URL lives only in the web-api example),
# and a single-env_example project (dokumenq) plans exactly as before — the
# accumulate change is invisible to it.

set -uo pipefail
# shellcheck disable=SC2119  # the harness's run_apply is intentionally argless here
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

MANIFEST="${REPO_UNDER_TEST}/rumaq/manifest"
DOCTOR="${REPO_UNDER_TEST}/ops/doctor.sh"

# --- 1. the manifest pins: two enable_now rows, no disable_now for them -------
assert_eq "$(grep -c '^enable_now|rumaq-web-api\.service$' "${MANIFEST}")" "1" \
    "the web API carries exactly one enable_now row"
assert_eq "$(grep -c '^enable_now|rumaq-worker\.service$' "${MANIFEST}")" "1" \
    "the worker carries exactly one enable_now row"
assert_eq "$(grep -cE '^disable_now\|rumaq-(web-api|worker)\.service$' "${MANIFEST}")" "0" \
    "no disable_now row pauses a v2 app unit"

# --- 2. the env rows: three files, three examples, both URLs required ---------
for row in \
    'env|/etc/rumaq-app/web-api.env' \
    'env|/etc/rumaq-app/worker.env' \
    'env|/etc/rumaq-app/migrate.env' \
    'env_example|env/web-api.env.example' \
    'env_example|env/worker.env.example' \
    'env_example|env/migrate.env.example'; do
    assert_contains "$(cat "${MANIFEST}")" "${row}" "the manifest carries ${row}"
done
assert_contains "$(cat "${MANIFEST}")" 'requires|RUMAQ_DATABASE_URL RUMAQ_MIGRATOR_DATABASE_URL' \
    "the requires row names both database URLs"
assert_eq "$(grep -c '^requires|' "${MANIFEST}")" "3" \
    "the scraper's, the v2 units' and the v2 site's requires rows are the only ones"
for example in web-api worker migrate; do
    assert_file_exists "${REPO_UNDER_TEST}/rumaq/env/${example}.env.example" \
        "the ${example} example exists"
done

# --- 3. the doctor names the v2 app units and their listener ------------------
assert_contains "$(cat "${DOCTOR}")" \
    'autq-probe.timer rumaq-web-api.service rumaq-worker.service rumaq-backup.timer rumaq-v2-scheduled.timer; do' \
    "the doctor's unit loop covers both v2 app units, backup timer, and v2 scheduled timer"
# shellcheck disable=SC2016  # the needle is literal test source, not an expansion
assert_contains "$(cat "${DOCTOR}")" \
    '= "rumaq-web-api.service" ] || [ "$unit" = "rumaq-worker.service" ]' \
    "a missing v2 app unit is a hard failure"
assert_contains "$(cat "${DOCTOR}")" 'check_port 8095 "rumaq-app web API"' \
    "the doctor checks the v2 listener port"
assert_contains "$(cat "${DOCTOR}")" 'http://127.0.0.1:8095/readyz' \
    "the doctor probes the v2 /readyz"
assert_contains "$(cat "${DOCTOR}")" 'rumaq-app: 8095 is listening but /readyz fails' \
    "a failing v2 /readyz behind a listening port is a failure"

# --- 4. fixture: the requires guard refuses a CHANGE_ME in either URL ---------
new_sandbox
make_stubs
make_root
make_env
make_repo
make_fake_systemctl

printf 'RUMAQ_DATABASE_URL=postgres://rumaq_app:CHANGE_ME@127.0.0.1:5432/rumaq\nRUMAQ_PORT=8095\nRUMAQ_LOG_LEVEL=info\n' \
    >"${ROOT}/etc/rumaq-app/web-api.env"
chmod 600 "${ROOT}/etc/rumaq-app/web-api.env"
run_apply
assert_status 1 "a CHANGE_ME application URL refuses the pass"
assert_contains "${LAST_OUTPUT}" "RUMAQ_DATABASE_URL still carries the CHANGE_ME template value" \
    "the refusal names the application URL"

printf 'RUMAQ_DATABASE_URL=postgres://rumaq_app@127.0.0.1:5432/rumaq\nRUMAQ_PORT=8095\nRUMAQ_LOG_LEVEL=info\n' \
    >"${ROOT}/etc/rumaq-app/web-api.env"
chmod 600 "${ROOT}/etc/rumaq-app/web-api.env"
printf 'RUMAQ_MIGRATOR_DATABASE_URL=postgres://rumaq_migrator:CHANGE_ME@127.0.0.1:5432/rumaq\n' \
    >"${ROOT}/etc/rumaq-app/migrate.env"
chmod 600 "${ROOT}/etc/rumaq-app/migrate.env"
run_apply
assert_status 1 "a CHANGE_ME migrator URL refuses the pass"
assert_contains "${LAST_OUTPUT}" "RUMAQ_MIGRATOR_DATABASE_URL still carries the CHANGE_ME template value" \
    "the refusal names the migrator URL"

# --- 5. fixture: a clean pass validates the env files and activates -----------
printf 'RUMAQ_MIGRATOR_DATABASE_URL=postgres://rumaq_migrator@127.0.0.1:5432/rumaq\n' \
    >"${ROOT}/etc/rumaq-app/migrate.env"
chmod 600 "${ROOT}/etc/rumaq-app/migrate.env"
run_apply
assert_status 0 "a clean pass applies with the activation rows"
for unit in rumaq-web-api rumaq-worker; do
    assert_file_exists "${SYSTEMCTL_STATE_DIR}/${unit}.service.enabled" \
        "the pass enables ${unit}.service"
    assert_file_exists "${SYSTEMCTL_STATE_DIR}/${unit}.service.active" \
        "the pass starts ${unit}.service"
done
# The settled tree renders unchanged: the activation rows are already applied
# and the next pass is a no-op.
run_apply --dry-run
assert_status 0 "a settled tree renders unchanged in dry-run"
for unit in rumaq-web-api rumaq-worker; do
    assert_contains "${LAST_OUTPUT}" "unchanged  ${ROOT}/etc/systemd/system/${unit}.service (rumaq, config)" \
        "the dry-run leaves ${unit}.service unchanged"
done

# --- 6. the scraper's requires guard survives beside the v2 row ----------------
# requires rows accumulate per project, so the pre-existing RUMAQ_INGEST_URL
# guard stays enforced next to the v2 database URLs: an unedited scraper env
# still refuses the pass.
install -m 600 "${REPO_UNDER_TEST}/rumaq/env/scraper.env.example" "${ROOT}/etc/rumaq/scraper.env"
run_apply
assert_status 1 "an unedited scraper env still refuses the pass"
assert_contains "${LAST_OUTPUT}" "RUMAQ_INGEST_URL still carries the CHANGE_ME template value" \
    "the refusal names the scraper's ingest URL"
printf 'OPEN_ROUTER_KEY=fixture\nRUMAQ_INGEST_URL=https://rumaq.fixture.example.org/api/internal/ingest/prices\nRUMAQ_INGEST_SECRET=fixture\nRUMAQ_PUBLISH=true\n' \
    >"${ROOT}/etc/rumaq/scraper.env"
chmod 600 "${ROOT}/etc/rumaq/scraper.env"

# --- 7. bin/plan renders with all three declared examples ----------------------
# RUMAQ_DATABASE_URL is required and defined only in the web-api example, so an
# exit-0 plan proves the accumulate loop sourced every env_example row.
run_tool "${REPO}/bin/plan" --repo "${REPO}"
assert_status 0 "bin/plan renders the activation in template mode"
# The single-env_example regression, automated on the one single-row render
# project the fixture copy set carries (make_repo copies kajianq, not
# dokumenq): kajianq declares one env_example row and renders its nginx TLS
# paths from it, so the rendered plan carrying exactly the example's paths
# proves a single-row project sources its example once, unchanged. dokumenq's
# byte-identical plan is proven against the base commit in the PR body.
assert_contains "${LAST_OUTPUT}" \
    "ssl_certificate     /etc/letsencrypt/live/chat.example.org/fullchain.pem;" \
    "kajianq's single env_example still renders its values"

finish
