#!/usr/bin/env bash
# tests/docs.test.sh
#
# Invariant under test: the three documents the owner asked for are an index of
# the repository, not prose that can drift. Every resource row names an owner
# from the fixed set (kajianq/homepage/gunbatte/rumaq/host/vps/ops) and a config
# path that exists; every application row does the same; every project directory
# has a CODEOWNERS route; every deploy contract a manifest installs has a
# matching row in DEPLOY; every sudoers file that grants the helper is listed in
# ACCESS. A table that silently loses its Owner column, or a doc that points at
# a moved file, fails here.

set -uo pipefail
# shellcheck disable=SC2119
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

DOCS="${REPO_UNDER_TEST}/docs"
RESOURCES="${DOCS}/RESOURCES.md"
ACCESS="${DOCS}/ACCESS.md"
DEPLOY="${DOCS}/DEPLOY.md"
OWNERS="${REPO_UNDER_TEST}/CODEOWNERS"

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "${s}"
}

assert_file_exists "${RESOURCES}"
assert_file_exists "${ACCESS}"
assert_file_exists "${DEPLOY}"

# --- resource table: owner + existing config path on every row -------------
resource_rows=0
while IFS= read -r row; do
    case "${row}" in
        '| Resource'* | '| ---'* | '') continue ;;
    esac
    IFS='|' read -r _ resource _ _ owner config _ _ <<<"${row}"
    resource="$(trim "${resource}")"
    owner="$(trim "${owner}")"
    config="$(trim "${config}")"
    [ -n "${resource}" ] || continue
    resource_rows=$((resource_rows + 1))
    case "${owner}" in
        kajianq | homepage | gunbatte | rumaq | host | vps | ops) ok ;;
        *) bad "resource '${resource}' has no valid Owner (got '${owner}')" ;;
    esac
    config="${config//\`/}"
    if [ -n "${config}" ] && [ -e "${REPO_UNDER_TEST}/${config}" ]; then
        ok
    else
        bad "resource '${resource}' config path '${config}' does not exist"
    fi
done < <(awk '/^## Resources/{f=1;next} f && /^## /{exit} f' "${RESOURCES}" | grep '^|')

if [ "${resource_rows}" -ge 45 ]; then
    ok
else
    bad "resource table parsed only ${resource_rows} rows (the table may have lost its columns)"
fi

# --- application table: owner + existing config path ----------------------
app_rows=0
while IFS= read -r row; do
    case "${row}" in
        '| App'* | '| ---'* | '') continue ;;
    esac
    IFS='|' read -r _ app _ _ _ owner config _ <<<"${row}"
    app="$(trim "${app}")"
    owner="$(trim "${owner}")"
    config="$(trim "${config}")"
    [ -n "${app}" ] || continue
    app_rows=$((app_rows + 1))
    case "${owner}" in
        kajianq | homepage | gunbatte | rumaq) ok ;;
        *) bad "application '${app}' has no project Owner (got '${owner}')" ;;
    esac
    config="${config//\`/}"
    [ -e "${REPO_UNDER_TEST}/${config}" ] ||
        bad "application '${app}' config path '${config}' does not exist"
done < <(awk '/^## Applications/{f=1;next} f && /^## /{exit} f' "${RESOURCES}" | grep '^|')
if [ "${app_rows}" -ge 4 ]; then
    ok
else
    bad "application table parsed only ${app_rows} rows"
fi

# --- every manifest has an installable deploy contract and a DEPLOY row ----
for app in homepage gunbatte rumaq; do
    assert_file_exists "${REPO_UNDER_TEST}/${app}/deploy.conf"
    assert_contains "$(cat "${DEPLOY}")" "vps-deploy ${app}" "DEPLOY documents ${app}'s helper invocation"
    assert_contains "$(cat "${DEPLOY}")" "/etc/vps/deploy/${app}.conf" "DEPLOY names ${app}'s installed contract"
done

# --- every project directory has a CODEOWNERS route -----------------------
for dir in kajianq homepage gunbatte rumaq host ops vps docs bin tests runbook .github; do
    assert_contains "$(cat "${OWNERS}")" "/${dir}/ @" "CODEOWNERS routes /${dir}/"
done
assert_not_contains "$(cat "${OWNERS}")" "/systemd/ @" "CODEOWNERS has no dead top-level systemd route"

# --- every sudoers grant is documented in ACCESS -------------------------
grant_count=0
while IFS= read -r dst; do
    grant_count=$((grant_count + 1))
    assert_contains "$(cat "${ACCESS}")" "${dst}" "ACCESS lists the grant ${dst}"
done < <(awk -F'|' '$1=="artifact" && $2=="sudoers" {print $4}' "${REPO_UNDER_TEST}"/*/manifest)
if [ "${grant_count}" -ge 3 ]; then
    ok
else
    bad "found only ${grant_count} sudoers grants"
fi

# Every grant that is not KajianQ's frozen one must name the helper and its app.
for app in homepage gunbatte rumaq; do
    sudoers="${REPO_UNDER_TEST}/${app}/sudoers"
    [ -d "${sudoers}" ] || continue
    while IFS= read -r file; do
        assert_contains "$(cat "${file}")" "vps-deploy ${app}" \
            "$(basename "${file}") grants only the helper for ${app}"
        assert_not_contains "$(cat "${file}")" "NOPASSWD: ALL" \
            "$(basename "${file}") has no blanket grant"
    done < <(find "${sudoers}" -type f -name '*')
done

# --- the docs do not contradict each other on the app set -----------------
assert_contains "$(cat "${ACCESS}")" "docs/RESOURCES.md" "ACCESS cross-references RESOURCES"
assert_contains "$(cat "${ACCESS}")" "docs/DEPLOY.md" "ACCESS cross-references DEPLOY"
assert_contains "$(cat "${DEPLOY}")" "docs/RESOURCES.md" "DEPLOY cross-references RESOURCES"
assert_contains "$(cat "${DEPLOY}")" "docs/ACCESS.md" "DEPLOY cross-references ACCESS"

# --- every app named in RESOURCES has a manifest and deploy contract ------
for app in homepage gunbatte rumaq; do
    assert_file_exists "${REPO_UNDER_TEST}/${app}/manifest"
    assert_contains "$(cat "${RESOURCES}")" "\`${app}/manifest\`" "RESOURCES names ${app}/manifest"
done

finish
