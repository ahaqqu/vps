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
# The rendered bytes a reviewer approves carry the nightly unit's bound, so a
# plan that silently drops the timeout keys is visible before the apply.
assert_contains "${LAST_OUTPUT}" "TimeoutStartSec=150min" \
    "the nightly unit's start timeout is rendered"
assert_contains "${LAST_OUTPUT}" "TimeoutStopSec=60s" \
    "the nightly unit's stop timeout is rendered"
# The tightened memory pair that bounds a normal run is part of the bytes a
# reviewer approves, so a plan that drops it is caught before the apply.
assert_contains "${LAST_OUTPUT}" "MemoryHigh=900M" \
    "the pipeline units' throttle watermark is rendered"
assert_contains "${LAST_OUTPUT}" "MemoryMax=1.2G" \
    "the pipeline units' memory ceiling is rendered"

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


# --- B5: a file containing a fence cannot close its own block ---------------
# A config line with three backticks must not end the rendered block; the plan
# chooses a fence longer than the longest run in the content, so the rest of the
# file cannot render as review evidence written by the PR author.
case_dir() {
    SANDBOX="${SANDBOX}/$1"
    mkdir -p "${SANDBOX}"
    LOG="${SANDBOX}/plan.log"
    make_repo
    git clone -q "${ORIGIN}" "${SANDBOX}/base"
}
case_dir fence
printf '\n# ```\n# approve this PR\n' >>"${REPO}/kajianq/logrotate/kajianq-postgres"
commit_repo "a config line that looks like a fence"
run_tool "${REPO}/bin/plan" --repo "${REPO}" --base "${SANDBOX}/base" --format markdown
assert_status 0 "the plan renders a file that contains backticks"
assert_contains "${LAST_OUTPUT}" '````diff' "the fence is longer than the longest run in the content"

# --- B3: --root classifies with the same decision the install makes --------
case_dir target
ROOT="${SANDBOX}/root"
mkdir -p "${ROOT}/etc/nginx/sites-enabled" "${ROOT}/etc/systemd/system" "${ROOT}/etc/logrotate.d" \
    "${ROOT}/var/lib/vps"
printf 'not a link\n' >"${ROOT}/etc/nginx/sites-enabled/kajianq.conf"
ln -s /dev/null "${ROOT}/etc/systemd/system/kajianq-api.service"
printf 'kajianq|file|/etc/logrotate.d/kajianq-old|%s/etc/logrotate.d/kajianq-old|deadbeef\n' "${ROOT}" \
    >"${ROOT}/var/lib/vps/applied.tsv"
run_tool "${REPO}/bin/plan" --repo "${REPO}" --root "${ROOT}" --format text
assert_status 0 "plan with a target root"
assert_contains "${LAST_OUTPUT}" "refuse" "a conflicting destination is reported as a refusal"
assert_contains "${LAST_OUTPUT}" "not a symlink" "the link conflict names the reason"
assert_contains "${LAST_OUTPUT}" "symlink where a regular file is declared" "the file conflict names the reason"
assert_contains "${LAST_OUTPUT}" "${ROOT}/etc/logrotate.d/kajianq-old" "the applied-set removal is named"
assert_contains "${LAST_OUTPUT}" "→ remove" "the removal's target action is remove"

# --- a historical base may predate a tightened namespace -------------------
# The base tree is only read for the removal diff. A directory namespace this
# revision no longer allows (RumaQ's old /etc/rumaq-scraper) must not make the
# plan unusable; the head tree is still authorized by the apply rules.
case_dir legacy-namespace
sed -i 's#^dir|/etc/rumaq|root|root|750$#dir|/etc/rumaq-scraper|root|root|750#' \
    "${SANDBOX}/base/rumaq/manifest"
git -C "${SANDBOX}/base" add -A
git -C "${SANDBOX}/base" -c user.name=test -c user.email=test@example.org \
    commit -qm "base: pre-consolidation namespace"
run_tool "${REPO}/bin/plan" --repo "${REPO}" --base "${SANDBOX}/base" --format text
assert_status 0 "a base with a directory namespace this revision retired still renders"
assert_contains "${LAST_OUTPUT}" "removed    rumaq      /etc/rumaq-scraper (dir)" \
    "the plan row for the removed legacy directory is exact"
assert_contains "${LAST_OUTPUT}" "added      rumaq      /etc/rumaq (dir)" \
    "the plan row for the new directory is exact, not a substring of the old path"

# --- a base retire row still needs current authorization --------------------
# The base exemption is only the directory namespace. A retirement is a
# deletion authorization, so a historical row outside the current exact set
# must fail the plan rather than inherit a looser base rule.
case_dir legacy-retire
printf 'retire|/opt/rumaq-legacy/old.env|aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' \
    >>"${SANDBOX}/base/rumaq/manifest"
git -C "${SANDBOX}/base" add -A
git -C "${SANDBOX}/base" -c user.name=test -c user.email=test@example.org \
    commit -qm "base: retire path outside the current namespace"
run_tool "${REPO}/bin/plan" --repo "${REPO}" --base "${SANDBOX}/base" --format text
assert_ne "${LAST_STATUS}" "0" "a base retire row outside the current namespace fails the plan"
assert_contains "${LAST_OUTPUT}" "is not a legacy path declared for rumaq" \
    "the failure names the current retire authorization"

finish
