#!/usr/bin/env bash
# tests/manifest.test.sh
#
# Invariant under test: the manifest cannot reach another project's files or
# produce an install the applier cannot roll back. Adversarial cases, each a
# one-line manifest edit: a destination outside the project's basename namespace
# (the cross-project write), a destination declared twice, a leading-zero mode
# that would install one mode and compare another, an unknown directive or kind,
# a relative destination, a missing source, a source-less project (no README),
# and a link with a real mode. Every one must refuse before anything is written.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
BASE="${SANDBOX}"
case_dir() {
    SANDBOX="${BASE}/$1"
    mkdir -p "${SANDBOX}"
    STUB_LOG="${SANDBOX}/stub.log"
    LOG="${SANDBOX}/apply.log"
    export STUB_LOG
    make_stubs
    make_root
    make_env
    make_repo
}

assert_manifest_refused() {
    local what="$1" needle="$2"
    assert_ne "${LAST_STATUS}" "0" "${what} is refused"
    assert_contains "${LAST_OUTPUT}" "${needle}" "${what} names the reason"
    assert_no_file "${ROOT}/etc/systemd/system/kajianq-api.service"
    assert_no_file "${ROOT}/var/lib/vps/applied"
}

# 1. a destination outside this project's namespace (another project's site)
case_dir namespace
sed -i 's|/etc/nginx/sites-available/kajianq.conf|/etc/nginx/sites-available/rumaq.conf|' \
    "${REPO}/kajianq/manifest"
commit_repo "escape the namespace"
run_apply
assert_manifest_refused "cross-project destination" "does not carry project kajianq"

# 2. the same destination declared by two projects
case_dir duplicate
mkdir -p "${REPO}/host"
printf 'artifact|config|README.md|/etc/systemd/system/kajianq-api.service|root|root|644|systemd\n' \
    >>"${REPO}/host/manifest"
commit_repo "duplicate destination"
run_apply
assert_manifest_refused "duplicate destination" "already declared"

# 3. a mode in the form `stat -c %a` does not print
case_dir mode
sed -i 's/|644|systemd$/|0644|systemd/' "${REPO}/kajianq/manifest"
commit_repo "leading-zero mode"
run_apply
assert_manifest_refused "leading-zero mode" "must be the form stat -c %a prints"

# 4. an unknown directive
case_dir directive
printf 'frobnicate|yes\n' >>"${REPO}/kajianq/manifest"
commit_repo "unknown directive"
run_apply
assert_manifest_refused "unknown directive" "unknown directive"

# 5. an unknown artifact kind
case_dir kind
sed -i 's/^artifact|config|systemd\/kajianq-api.service/artifact|magic|systemd\/kajianq-api.service/' \
    "${REPO}/kajianq/manifest"
commit_repo "unknown kind"
run_apply
assert_manifest_refused "unknown kind" "unknown artifact kind"

# 6. an unknown validator
case_dir validator
sed -i 's/^artifact|config|systemd\/kajianq-api.service|\(.*\)|systemd$/artifact|config|systemd\/kajianq-api.service|\1|telepathy/' \
    "${REPO}/kajianq/manifest"
commit_repo "unknown validator"
run_apply
assert_manifest_refused "unknown validator" "unknown validator"

# 7. a relative destination
case_dir relative
sed -i 's|/etc/logrotate.d/kajianq-proxy|etc/logrotate.d/kajianq-proxy|' "${REPO}/kajianq/manifest"
commit_repo "relative destination"
run_apply
assert_manifest_refused "relative destination" "destination must be absolute"

# 8. a source that does not exist
case_dir missing-source
sed -i 's|systemd/kajianq-api.service|systemd/kajianq-api-missing.service|' "${REPO}/kajianq/manifest"
commit_repo "missing source"
run_apply
assert_manifest_refused "missing source" "is not a tracked regular file"

# 9. a project without the README that explains what it owns
case_dir no-readme
rm -f "${REPO}/kajianq/README.md"
commit_repo "drop the project README"
run_apply
assert_manifest_refused "project without README" "has no README.md"

# 10. a link that carries a mode
case_dir link-mode
sed -i 's#sites-enabled/kajianq.conf|root|root|-|none#sites-enabled/kajianq.conf|root|root|644|none#' \
    "${REPO}/kajianq/manifest"
commit_repo "link with a mode"
run_apply
assert_manifest_refused "link with a mode" "a link's mode must be '-'"

# 11. an artifact row may not target an operator-owned env file --------------
# The applier sources an env file as root and never installs it; a row that
# could overwrite one would replace the file the next pass reads.
case_dir artifact-env
printf 'artifact|config|env/scraper.env.example|/etc/rumaq/scraper.env|root|root|600|shell\n' \
    >>"${REPO}/rumaq/manifest"
commit_repo "install the service env as an artifact"
run_apply
assert_manifest_refused "artifact env file" "is an operator-owned env file; declare it with env|"

# 13. a retire row may not name a host file outside its exact legacy set -----
# The retirement namespace is an exact-path list, not a directory root: a typo
# or a widened path must refuse before anything is deleted.
case_dir retire-foreign
sed -i 's#^retire|/etc/rumaq-scraper/render.env|.*#retire|/etc/passwd|aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa#' \
    "${REPO}/rumaq/manifest"
commit_repo "retire a host file outside the legacy set"
run_apply
assert_manifest_refused "foreign retire path" "is not a legacy path declared for rumaq"

case_dir retire-nested
sed -i 's#^retire|/usr/local/sbin/rumaq-scraper-ingest-url|.*#retire|/usr/local/sbin/rumaq-scraper-ingest-url/extra|aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa#' \
    "${REPO}/rumaq/manifest"
commit_repo "retire a nested path outside the legacy set"
run_apply
assert_manifest_refused "nested retire path" "is not a legacy path declared for rumaq"

case_dir retire-other-project
sed -i 's#^retire|/usr/local/sbin/rumaq-scraper-ingest-url|.*#retire|/usr/local/sbin/gunbatte-nginx-reconcile|aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa#' \
    "${REPO}/rumaq/manifest"
commit_repo "retire another project's helper"
run_apply
assert_manifest_refused "another project's retire path" "is not a legacy path declared for rumaq"

# 12. `env` is not an artifact validator: the env directive owns that gate ----
case_dir env-validator
sed -i 's/^artifact|config|logrotate\/kajianq-proxy|\(.*\)|logrotate$/artifact|config|logrotate\/kajianq-proxy|\1|env/' \
    "${REPO}/kajianq/manifest"
commit_repo "name the env validator on an artifact row"
run_apply
assert_manifest_refused "artifact env validator" "unknown validator env"

# 14. the plan's base exemption cannot be enabled from apply's environment ----
# bin/plan passes `base` explicitly to the historical render. Apply must still
# refuse the old directory even if a caller exports a plan-only switch.
case_dir legacy-dir-apply
sed -i 's#^dir|/etc/rumaq|root|root|750#dir|/etc/rumaq-scraper|root|root|750#' \
    "${REPO}/rumaq/manifest"
commit_repo "apply a directory outside the current namespace"
export VPS_PLAN_BASE=1
run_apply
unset VPS_PLAN_BASE
assert_manifest_refused "a legacy dir under a plan-only environment switch" \
    "outside rumaq's directory namespace"

finish
