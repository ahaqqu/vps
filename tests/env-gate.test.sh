#!/usr/bin/env bash
# tests/env-gate.test.sh
#
# Invariant under test: an operator-owned env value that the box cannot work
# without is refused while it still holds the template value, by both the
# applier and the root helper that copies it. The render.env example ships a
# non-URL placeholder, rumaq's manifest requires the variable (so the applier
# refuses CHANGE_ME even though no rumaq artifact renders a placeholder), and
# the repair helper refuses the template value and the documented .example
# hostnames before it opens the live env file.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo

EXAMPLE="${REPO_UNDER_TEST}/rumaq/env/render.env.example"
LIVE_RENDER="${ROOT}/etc/rumaq-scraper/render.env"
REAL_URL=https://ingest.rumaq.invalid/api/internal/ingest/prices

# --- 1. the shipped template is unmistakably not a URL ----------------------
assert_contains "$(cat "${EXAMPLE}")" "RUMAQ_INGEST_URL=CHANGE_ME" \
    "the render.env template ships CHANGE_ME, not a working URL"
assert_not_contains "$(cat "${EXAMPLE}")" "https://" \
    "the template carries no URL that the helper would accept"

# --- 2. the applier refuses an unedited render.env and installs nothing -----
install -m 600 "${EXAMPLE}" "${LIVE_RENDER}"
run_apply
assert_ne "${LAST_STATUS}" "0" "an unedited render.env refuses the apply"
assert_contains "${LAST_OUTPUT}" "RUMAQ_INGEST_URL still carries the CHANGE_ME template value" \
    "the refusal names the variable and its template value"
assert_contains "${LAST_OUTPUT}" "/etc/rumaq-scraper/env, /etc/rumaq-scraper/render.env" \
    "the refusal names the project's env files, not only the first one"
assert_no_file "${ROOT}/var/lib/vps/applied.tsv" "nothing is installed while the template value is present"
assert_file_exists "${LIVE_RENDER}" "the operator's file is left in place"

# --- 3. a filled render.env is accepted (the refusal is not vacuous) --------
make_env
run_apply
assert_status 0 "a filled render.env applies"

# --- 4. the repair helper refuses the template value ------------------------
# The installed helper names fixed /etc paths; substitute those two literals
# for fixture paths so the test runs the shipped bytes, as the wrapper test
# does.
sed -e "s#^ENV_FILE=/etc/rumaq-scraper/env#ENV_FILE=${SANDBOX}/env#" \
    -e "s#^RENDER_ENV=/etc/rumaq-scraper/render.env#RENDER_ENV=${SANDBOX}/render.env#" \
    "${REPO_UNDER_TEST}/rumaq/bin/rumaq-scraper-ingest-url" >"${SANDBOX}/ingest-url"
chmod +x "${SANDBOX}/ingest-url"
printf 'GEMINI_API_KEY=fixture\nRUMAQ_INGEST_URL=%s\nRUMAQ_PUBLISH=true\n' "${REAL_URL}" >"${SANDBOX}/env"
chmod 600 "${SANDBOX}/env"
cp -a -- "${SANDBOX}/env" "${SANDBOX}/env.before"
printf 'RUMAQ_INGEST_URL=CHANGE_ME\n' >"${SANDBOX}/render.env"

run_tool "${SANDBOX}/ingest-url"
assert_ne "${LAST_STATUS}" "0" "the repair helper refuses CHANGE_ME"
assert_contains "${LAST_OUTPUT}" "still the template value" "the refusal names the template value"
assert_contains "${LAST_OUTPUT}" "nothing was written" "the refusal says no write happened"
assert_file_eq "${SANDBOX}/env" "${SANDBOX}/env.before" "the live env file is untouched"

# The old template's .example.org URL is refused too: restoring that line would
# otherwise hand the nightly job a hostname that resolves nowhere.
printf 'RUMAQ_INGEST_URL=https://rumaq.example.org/api/internal/ingest/prices\n' >"${SANDBOX}/render.env"
run_tool "${SANDBOX}/ingest-url"
assert_ne "${LAST_STATUS}" "0" "the repair helper refuses the .example hostname"
assert_contains "${LAST_OUTPUT}" "still the template value" "the .example refusal is explicit"
assert_file_eq "${SANDBOX}/env" "${SANDBOX}/env.before" "the live env file is still untouched"

# --- 5. the helper still writes a real URL (positive control) --------------
printf 'RUMAQ_INGEST_URL=%s\n' "${REAL_URL}" >"${SANDBOX}/render.env"
run_tool "${SANDBOX}/ingest-url"
assert_status 0 "the repair helper writes a real ingest URL"
assert_contains "$(cat "${SANDBOX}/env")" "RUMAQ_INGEST_URL=${REAL_URL}" "the live env carries the new URL"
assert_eq "$(stat -c '%a' "${SANDBOX}/env")" "600" "the helper re-asserts the root-only mode"

finish
