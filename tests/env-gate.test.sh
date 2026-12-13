#!/usr/bin/env bash
# tests/env-gate.test.sh
#
# Invariant under test: the single operator-owned env file is the only source of
# the scraper's service variables, and an unedited copy is refused. The template
# ships RUMAQ_INGEST_URL=CHANGE_ME deliberately; rumaq's manifest requires the
# variable, so the applier refuses the placeholder even though no rumaq artifact
# renders it. The template names OPEN_ROUTER_KEY (legacy v1) and
# GEMINI_API_KEY (Phase 5 v2 extraction, categorization & grounding, isolated
# from /etc/rumaq-app/*.env.example). The live file is never installed or
# rewritten by the applier, so a filled file (including RUMAQ_PUBLISH=true)
# survives an apply byte-for-byte.
# bin/plan still renders the committed template, where CHANGE_ME is expected.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo

EXAMPLE="${REPO_UNDER_TEST}/rumaq/env/scraper.env.example"
LIVE="${ROOT}/etc/rumaq/scraper.env"
REAL_URL=https://rumaq.fixture.example.org/api/internal/ingest/prices

# --- 1. one template, and it ships CHANGE_ME, not a working URL -------------
assert_file_exists "${EXAMPLE}" "the single scraper env template exists"
assert_no_file "${REPO_UNDER_TEST}/rumaq/env/render.env.example" \
    "the separate render.env template is gone"
assert_no_file "${REPO_UNDER_TEST}/rumaq/bin/rumaq-scraper-ingest-url" \
    "the ingest-url repair helper is gone"
assert_contains "$(cat "${EXAMPLE}")" "RUMAQ_INGEST_URL=CHANGE_ME" \
    "the single template ships CHANGE_ME, not a working URL"
assert_not_contains "$(cat "${EXAMPLE}")" "RUMAQ_INGEST_URL=https://" \
    "the template's active URL line is deliberately not a URL"
assert_contains "$(cat "${EXAMPLE}")" "OPEN_ROUTER_KEY=" \
    "the template's key placeholder is OPEN_ROUTER_KEY"
assert_contains "$(cat "${EXAMPLE}")" "GEMINI_API_KEY=" \
    "the template declares GEMINI_API_KEY= for Phase 5 v2"
for v2_example in \
    "${REPO_UNDER_TEST}/rumaq/env/web-api.env.example" \
    "${REPO_UNDER_TEST}/rumaq/env/worker.env.example" \
    "${REPO_UNDER_TEST}/rumaq/env/migrate.env.example"; do
    assert_not_contains "$(cat "${v2_example}")" "GEMINI_" \
        "$(basename "${v2_example}") carries no GEMINI_* variable"
done

# --- 2. the applier refuses an unedited copy and installs nothing -----------
install -m 600 "${EXAMPLE}" "${LIVE}"
run_apply
assert_ne "${LAST_STATUS}" "0" "an unedited single env file refuses the apply"
assert_contains "${LAST_OUTPUT}" "RUMAQ_INGEST_URL still carries the CHANGE_ME template value" \
    "the refusal names the variable and its template value"
assert_contains "${LAST_OUTPUT}" "/etc/rumaq/scraper.env" \
    "the refusal names the single live path"
assert_no_file "${ROOT}/var/lib/vps/applied.tsv" "nothing is installed while the template value is present"
assert_file_exists "${LIVE}" "the operator's file is left in place"

# --- 3. a filled file is accepted, and the applier never rewrites it --------
make_env
before="$(sha256sum "${LIVE}" | cut -d' ' -f1)"
run_apply
assert_status 0 "a filled single env file applies"
assert_eq "$(sha256sum "${LIVE}" | cut -d' ' -f1)" "${before}" \
    "the applier leaves the operator-owned env file byte-for-byte"
assert_contains "$(cat "${LIVE}")" "RUMAQ_PUBLISH=true" \
    "RUMAQ_PUBLISH stays a live value in the single file"
assert_contains "$(cat "${LIVE}")" "RUMAQ_INGEST_URL=${REAL_URL}" \
    "RUMAQ_INGEST_URL lives in the same file"

# --- 4. bin/plan renders the committed template without refusing it ---------
# The applier's live gate and the plan renderer read the same example; CHANGE_ME
# is expected only in the plan path, never in an apply.
run_tool "${REPO}/bin/plan" --repo "${REPO}" --format text
assert_status 0 "the plan renders the committed CHANGE_ME template"

finish
