#!/usr/bin/env bash
# tests/ci.test.sh
#
# Static guards for the review surface itself:
#   A10 — the plan renderer (which runs pull-request code) is a job without a
#         write token or secrets, and the posting job never checks out or runs
#         PR code: it downloads the rendered file and posts it.
#   B2  — the systemd verdict (defect regex plus residual/tolerance rules) has
#         one definition, shared by the applier and tests/verify-units.sh, so
#         CI cannot be green on a unit the box would refuse.
#   B1  — the deploy env template carries the migration preflight's DATABASE_URL
#         block (the variable migration-check.sh requires).
# These are repository-shape facts, so they are asserted from the files rather
# than by driving a workflow.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
CI="${REPO_UNDER_TEST}/.github/workflows/ci.yml"

job_block() {
    awk -v job="  $1:" '
        $0 == job { inside = 1; print; next }
        inside && /^  [a-zA-Z0-9_-]+:$/ { exit }
        inside { print }
    ' "${CI}"
}

# --- A10: the rendering job has no write token and no secrets ---------------
render_block="$(job_block plan-render)"
assert_ne "${render_block}" "" "the plan-render job exists"
assert_contains "${render_block}" "contents: read" "the render job asks only for contents: read"
assert_not_contains "${render_block}" "pull-requests: write" "the render job cannot write a comment"
assert_not_contains "${render_block}" "secrets." "the render job receives no secrets"
assert_contains "${render_block}" "upload-artifact" "the render job publishes the plan as an artifact"

# --- A10: the posting job never executes PR code ---------------------------
post_block="$(job_block plan-post)"
assert_ne "${post_block}" "" "the plan-post job exists"
assert_contains "${post_block}" "needs: plan-render" "posting waits for the rendered artifact"
assert_contains "${post_block}" "download-artifact" "posting consumes the artifact"
assert_contains "${post_block}" "pull-requests: write" "posting is the only job with the write token"
assert_not_contains "${post_block}" "actions/checkout" "the posting job never checks out PR code"
assert_contains "${post_block}" "-F body=@comment.md" "the plan is posted as a file, not evaluated as shell"
assert_not_contains "$(job_block plan-render)" "GITHUB_ENV" "the render job exports no environment into a later job"

# --- B2: one systemd verdict for both gates --------------------------------
# The regex and the residual/tolerance rules live in one module so the CI gate
# cannot accept a unit the applier refuses (issue #30). A second copy of either
# in the test file is the drift this guard exists to catch.
# shellcheck disable=SC2126  # one logical count across several files
defect_defs="$(grep -h '^SYSTEMD_DEFECT_RE=' "${REPO_UNDER_TEST}/bin/lib.sh" "${REPO_UNDER_TEST}"/bin/lib/*.sh | wc -l | tr -d ' ')"
assert_eq "${defect_defs}" "1" "the systemd defect regex is defined once in the lib modules"
assert_file_exists "${REPO_UNDER_TEST}/bin/lib/systemd.sh"
assert_contains "$(cat "${REPO_UNDER_TEST}/bin/lib/systemd.sh")" 'SYSTEMD_DEFECT_RE' \
    "the shared module owns the defect regex"
assert_contains "$(cat "${REPO_UNDER_TEST}/bin/lib/systemd.sh")" 'systemd_residual_defects' \
    "the shared module owns the residual filter"
assert_contains "$(cat "${REPO_UNDER_TEST}/tests/verify-units.sh")" 'systemd_residual_defects' \
    "verify-units uses the shared residual filter"
assert_contains "$(cat "${REPO_UNDER_TEST}/bin/apply")" 'systemd_residual_defects' \
    "the applier uses the same residual filter"
# shellcheck disable=SC2016  # the needle is a literal parser fragment, not an expansion
assert_not_contains "$(cat "${REPO_UNDER_TEST}/tests/verify-units.sh")" 'cmd="${line#*Command }"' \
    "verify-units does not carry a second tolerance parser"
assert_not_contains "$(cat "${REPO_UNDER_TEST}/tests/verify-units.sh")" "failed to parse" \
    "verify-units does not carry a second copy of the pattern"

# --- B1: the split modules and the shared deploy grammar are linted ---------
assert_contains "$(job_block shellcheck)" "bin/lib/*.sh" \
    "shellcheck covers the split lib modules"
assert_contains "$(job_block shellcheck)" "vps/lib/vps-deploy-config.sh" \
    "shellcheck covers the shared deploy grammar"

# --- B1: the deploy env template names the preflight variable --------------
deploy_env="$(cat "${REPO_UNDER_TEST}/kajianq/env/deploy.env.example")"
assert_contains "${deploy_env}" "DATABASE_URL=postgres://kajianq:<db-password>@localhost:15433/kajianq" \
    "the migration preflight's DATABASE_URL block is present"
assert_contains "${deploy_env}" "KAJIANQ_DEPLOY_USER=kajianq-deploy" \
    "the deploy identity the preflight runs under is templated"
assert_contains "${deploy_env}" "KAJIANQ_DEPLOY_ROOT=/srv/kajianq" \
    "the deployed tree the preflight targets is templated"

# --- one home for the service-verb set -------------------------------------
# A verb hand-added to one list but not another used to change what the parser
# means, including a fall-through that ran a full deploy. The set is one
# constant asked through one predicate by parsing, validation, dispatch and the
# verb's own implementation.
helper="${REPO_UNDER_TEST}/vps/bin/vps-deploy"
assert_eq "$(grep -c '^SERVICE_VERBS=' "${helper}")" "1" \
    "the service-verb set is defined once"
assert_eq "$(grep -cF 'start | stop | restart | status' "${helper}")" "0" \
    "the verb set is not re-enumerated as a case list"
assert_eq "$(grep -c 'is_service_verb "' "${helper}")" "4" \
    "the one predicate is asked by parsing, validation, dispatch and the verb implementation"

finish
