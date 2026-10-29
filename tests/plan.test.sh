#!/usr/bin/env bash
# tests/plan.test.sh
#
# Invariant under test: the plan a reviewer reads is rendered from the same
# manifests the applier installs, with example values only, and it reports
# added, modified and removed artifacts — not just edited template lines. The
# trap: a plan that silently renders nothing when a placeholder has no example
# value, which would show an empty diff on the exact PR that breaks the render.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_repo

# --- no base: every artifact is shown as added ------------------------------
run_tool "${REPO}/bin/plan" --repo "${REPO}" --format text
assert_status 0 "plan without a base"
assert_contains "${LAST_OUTPUT}" "added" "a fresh tree's artifacts are additions"
assert_contains "${LAST_OUTPUT}" "kajianq" "the project column is rendered"
assert_contains "${LAST_OUTPUT}" "/etc/nginx/sites-available/kajianq.conf" "the site is in the plan"

BASE="${SANDBOX}/base"
git clone -q "${ORIGIN}" "${BASE}"

# --- unchanged: head equals base --------------------------------------------
run_tool "${REPO}/bin/plan" --repo "${REPO}" --base "${BASE}" --format markdown
assert_status 0 "plan against an identical base"
assert_contains "${LAST_OUTPUT}" "No rendered changes" "identical trees have no rendered diff"

# --- modified: a unit edit shows a rendered diff -----------------------------
printf '\n# plan-test change\n' >>"${REPO}/kajianq/systemd/kajianq-api.service"
commit_repo "plan: change the api unit"
run_tool "${REPO}/bin/plan" --repo "${REPO}" --base "${BASE}" --format markdown
assert_status 0 "plan with a modified artifact"
assert_contains "${LAST_OUTPUT}" "| modified | kajianq |" "the unit is reported modified"
assert_contains "${LAST_OUTPUT}" "+# plan-test change" "the rendered diff carries the change"
assert_contains "${LAST_OUTPUT}" "<details>" "the diff is collapsible in the PR summary"

# --- removed: dropping a manifest row is visible ----------------------------
sed -i '/logrotate\/kajianq-postgres/d' "${REPO}/kajianq/manifest"
rm -f "${REPO}/kajianq/logrotate/kajianq-postgres"
commit_repo "plan: drop the postgres rotation"
run_tool "${REPO}/bin/plan" --repo "${REPO}" --base "${BASE}" --format text
assert_status 0 "plan with a removed artifact"
assert_contains "${LAST_OUTPUT}" "removed" "the dropped artifact is reported removed"
assert_contains "${LAST_OUTPUT}" "/etc/logrotate.d/kajianq-postgres" "the removed destination is named"

# --- an unrenderable placeholder is a plan failure, not an empty diff -------
printf '\n# __KAJIANQ_PLAN_TOKEN__\n' >>"${REPO}/kajianq/nginx/kajianq.conf"
commit_repo "plan: unhandled placeholder"
run_tool "${REPO}/bin/plan" --repo "${REPO}" --format text
assert_ne "${LAST_STATUS}" "0" "an unrendered placeholder fails the plan"
assert_contains "${LAST_OUTPUT}" "left unrendered" "the plan names the placeholder"

finish
