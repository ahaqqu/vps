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

# --- A3: the DNS inventory and the doctor's sweep name the same records ----
dns_rows=0
while IFS= read -r row; do
    case "${row}" in
        '| Name'* | '| ---'* | '') continue ;;
    esac
    IFS='|' read -r _ name _ _ _ _ owner _ <<<"${row}"
    name="$(trim "${name}")"
    name="${name//\`/}"
    owner="$(trim "${owner}")"
    [ -n "${name}" ] || continue
    dns_rows=$((dns_rows + 1))
    assert_contains "$(cat "${REPO_UNDER_TEST}/ops/doctor.sh")" "${name}" \
        "the doctor resolves the DNS record ${name}"
    case "${owner}" in
        kajianq | homepage | gunbatte | rumaq | host) ok ;;
        *) bad "DNS record '${name}' has no valid Owner (got '$(trim "${owner}")')" ;;
    esac
done < <(awk '/^## DNS/{f=1;next} f && /^## /{exit} f' "${RESOURCES}" | grep '^|')
assert_eq "${dns_rows}" "7" "the DNS inventory carries every zone record"
assert_contains "$(cat "${REPO_UNDER_TEST}/ops/doctor.sh")" "DOCTOR_DNS_DIRECT" \
    "the doctor's direct-name list is executable inventory"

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
    for verb in start stop restart status; do
        assert_contains "$(cat "${DEPLOY}")" "vps-deploy ${app} ${verb}" \
            "DEPLOY documents ${app} ${verb}"
        assert_contains "$(cat "${ACCESS}")" "vps-deploy ${app} ${verb}" \
            "ACCESS documents ${app} ${verb}"
    done
done

# The service-verb contract is documented, not only granted: the bounded unit
# set, the timer refusal, the no-unit refusal and the still-PR-only ingress.
assert_contains "$(cat "${DEPLOY}")" "declares no units" \
    "DEPLOY states that an app with no units refuses the service verbs"
assert_contains "$(cat "${DEPLOY}")" "refuses every \`.timer\`" \
    "DEPLOY states the timer refusal"
assert_contains "$(cat "${DEPLOY}")" "PR-only" \
    "DEPLOY states that ingress and configuration stay PR-only"
assert_contains "$(cat "${ACCESS}")" "declares no units" \
    "ACCESS states that an app with no units refuses the service verbs"
assert_contains "$(cat "${ACCESS}")" "rumaq-scraper.timer" \
    "ACCESS names the live timer the service verbs cannot touch"
assert_contains "$(cat "${ACCESS}")" "PR-only" \
    "ACCESS states that ingress and configuration stay PR-only"

# The start/restart active wait is qualified by the contract kind everywhere it
# is promised: a kind=oneshot contract legitimately ends inactive after a
# successful run, so the unconditional wording would describe it as a failure.
assert_contains "$(cat "${ACCESS}")" "for a \`kind=service\` contract they then wait through" \
    "ACCESS qualifies the start/restart active wait by the contract kind"
assert_not_contains "$(cat "${ACCESS}")" "\`start\` and \`restart\` wait through" \
    "ACCESS promises no unconditional active wait"
assert_contains "$(cat "${DEPLOY}")" "units, and, for a \`kind=service\` contract," \
    "DEPLOY's enforcement list qualifies the active wait by the contract kind"
assert_not_contains "$(cat "${DEPLOY}")" "units, and waits (bounded)" \
    "DEPLOY's enforcement list promises no unconditional active wait"

# --- every project directory has a CODEOWNERS route -----------------------
for dir in kajianq homepage gunbatte rumaq host ops vps docs bin tests runbook .github; do
    assert_contains "$(cat "${OWNERS}")" "/${dir}/ @" "CODEOWNERS routes /${dir}/"
done
assert_not_contains "$(cat "${OWNERS}")" "/systemd/ @" "CODEOWNERS has no dead top-level systemd route"

# --- A4: the phase-2 ops posture is explicit and temporary ----------------
assert_contains "$(cat "${REPO_UNDER_TEST}/ops/manifest")" "dir|/srv/vps-ops|ahaqqu|kajianq-deploy|2775" \
    "ops keeps the group-writable phase-2 directory"
assert_contains "$(cat "${REPO_UNDER_TEST}/ops/manifest")" "doctor.sh|kajianq-deploy|kajianq-deploy|755" \
    "the doctor keeps its transitional phase-2 ownership"
assert_contains "$(cat "${REPO_UNDER_TEST}/ops/manifest")" "homepage no longer publishes a copy" \
    "ops/manifest states homepage no longer publishes the doctor"
assert_not_contains "$(cat "${REPO_UNDER_TEST}/ops/manifest")" "still publishes" \
    "ops/manifest no longer claims a live homepage publish"
assert_contains "$(cat "${DEPLOY}")" "Homepage no longer copies the file" \
    "DEPLOY states homepage no longer publishes doctor.sh"
assert_contains "$(cat "${DEPLOY}")" "no homepage step to wait" \
    "DEPLOY's cutover has no stale homepage publish step"
assert_contains "$(cat "${RESOURCES}")" "Homepage no longer publishes" \
    "RESOURCES states homepage no longer publishes doctor.sh"
assert_contains "$(cat "${REPO_UNDER_TEST}/ops/README.md")" "Homepage no longer publishes a copy" \
    "the ops README states homepage no longer publishes doctor.sh"

# --- A2: the homepage key switch is not a rollback fallback -----------------
RUNBOOK="${REPO_UNDER_TEST}/runbook/BOOTSTRAP.md"
assert_not_contains "$(cat "${RUNBOOK}")" "without a lockout" \
    "the runbook no longer promises the retired rsync as a fallback"
assert_contains "$(cat "${RUNBOOK}")" "fails closed (permission denied" \
    "the runbook states exactly how the legacy homepage rsync fails"
assert_contains "$(cat "${RUNBOOK}")" "vps-deploy homepage --rollback" \
    "the runbook names homepage's helper rollback"
assert_contains "$(cat "${RUNBOOK}")" "and your own key if you deploy by" \
    "the runbook authorizes the owner's key for manual deploys"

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

# --- A1: one deploy identity per app, no account carries two app grants ------
IDENTITIES="${REPO_UNDER_TEST}/vps/identities"
assert_file_exists "${IDENTITIES}" "the bootstrap's identity list exists"
declare -A APP_IDENTITY=()
identity_rows=0
while IFS='|' read -r name _group home _shell app _upload; do
    case "${name}" in '' | '#'*) continue ;; esac
    identity_rows=$((identity_rows + 1))
    APP_IDENTITY[${app}]="${name}"
    assert_contains "$(cat "${ACCESS}")" "\`${name}\`" "ACCESS names the ${app} identity ${name}"
    assert_contains "$(cat "${ACCESS}")" "${home}/.ssh/authorized_keys" \
        "ACCESS names the ${app} identity's authorized_keys path"
    assert_contains "$(cat "${REPO_UNDER_TEST}/bin/bootstrap")" "vps/identities" \
        "bootstrap reads the identity list"
done <"${IDENTITIES}"
assert_eq "${identity_rows}" "4" "four deploy identities are declared"
if [ -n "${APP_IDENTITY[homepage]:-}" ] && [ -n "${APP_IDENTITY[gunbatte]:-}" ] &&
    [ -n "${APP_IDENTITY[rumaq]:-}" ] && [ -n "${APP_IDENTITY[kajianq]:-}" ]; then
    ok
else
    bad "vps/identities does not name every app"
fi
mapfile -t identity_names < <(awk -F'|' '$1 !~ /^#/ && NF {print $1}' "${IDENTITIES}")
assert_eq "${#identity_names[@]}" "$(printf '%s\n' "${identity_names[@]}" | sort -u | wc -l)" \
    "no two apps share a deploy identity"

# Every app grant names its own identity, its own helper invocation, and the
# read-only diagnostics the shared doctor gate needs; no grant names another
# app's identity or the frozen kajianq-deploy account. It also names none of
# the other apps' helper invocations — an additive grant is how one repository
# key would reach another app, so the absence is asserted, not assumed.
for app in homepage gunbatte rumaq; do
    identity="${APP_IDENTITY[${app}]}"
    file="${REPO_UNDER_TEST}/${app}/sudoers/${identity}"
    assert_file_exists "${file}" "${app}'s grant file is named for ${identity}"
    assert_contains "$(cat "${file}")" "${identity} ALL=(root) NOPASSWD:" \
        "${identity} is the only grantee"
    assert_contains "$(cat "${file}")" "vps-deploy ${app}" \
        "${identity} grants only the helper for ${app}"
    assert_contains "$(cat "${file}")" "vps-deploy ${app} --rollback" \
        "${identity} can roll back only ${app}"
    for verb in start stop restart status; do
        assert_contains "$(cat "${file}")" "/usr/local/sbin/vps-deploy ${app} ${verb}" \
            "${identity} carries the bounded ${verb} verb"
    done
    assert_eq "$(grep -cE "/usr/local/sbin/vps-deploy ${app} (start|stop|restart|status)," "${file}")" \
        "4" "${identity} carries exactly four service-verb lines"
    assert_contains "$(cat "${file}")" "/usr/sbin/nginx -t" \
        "${identity} carries the doctor's nginx diagnostic"
    assert_contains "$(cat "${file}")" "/usr/bin/certbot certificates" \
        "${identity} carries the doctor's certbot diagnostic"
    assert_not_contains "$(cat "${file}")" "NOPASSWD: ALL" \
        "${identity} has no blanket grant"
    assert_not_contains "$(cat "${file}")" "kajianq-deploy ALL=" \
        "${identity} is not the shared account"
    for other in homepage gunbatte rumaq; do
        [ "${other}" = "${app}" ] && continue
        assert_not_contains "$(cat "${file}")" "vps-deploy ${other}" \
            "${identity} grants no ${other} helper invocation"
    done
done

# Every deploy contract uploads as its app's own identity.
for app in homepage gunbatte rumaq; do
    identity="${APP_IDENTITY[${app}]}"
    assert_contains "$(cat "${REPO_UNDER_TEST}/${app}/deploy.conf")" "upload_user=${identity}" \
        "${app}'s contract accepts only ${identity}'s artifact"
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

# --- D1: the legacy RumaQ grant is retired, and the docs say so ------------
RUNBOOK="${REPO_UNDER_TEST}/runbook/BOOTSTRAP.md"
RUMAQ_MANIFEST="${REPO_UNDER_TEST}/rumaq/manifest"
RUMAQ_README="${REPO_UNDER_TEST}/rumaq/README.md"
assert_contains "$(cat "${ACCESS}")" "/etc/sudoers.d/rumaq-scraper-deploy" \
    "ACCESS names the retired legacy fragment"
assert_contains "$(cat "${ACCESS}")" "After the first apply the installed grant files are four" \
    "ACCESS states the post-retirement grant count"
assert_contains "$(cat "${RUNBOOK}")" "/etc/sudoers.d/rumaq-scraper-deploy" \
    "the runbook names the retired fragment in the first-apply expectations"
assert_contains "$(cat "${RUNBOOK}")" "ls -l /etc/sudoers.d" \
    "the runbook's acceptance lists the installed grant set"
assert_contains "$(cat "${RUMAQ_MANIFEST}")" "retire|/etc/sudoers.d/rumaq-scraper-deploy|" \
    "rumaq's manifest declares the pinned retirement"
assert_contains "$(cat "${RUMAQ_README}")" "retires" \
    "the rumaq README documents the retirement"

# --- D2: keys are appended per project and checked by fingerprint ----------
assert_not_contains "$(cat "${RUNBOOK}")" "grep -c . /home/*-deploy" \
    "the runbook no longer counts authorized_keys lines"
assert_contains "$(cat "${RUNBOOK}")" "ssh-keygen -lf" \
    "the runbook checks key fingerprints"
assert_contains "$(cat "${RUNBOOK}")" "every key is in exactly one account" \
    "the runbook states the one-account invariant"
assert_contains "$(cat "${ACCESS}")" "Between steps 1 and 3 the same key is in two accounts" \
    "ACCESS states the cutover window instead of claiming it never happens"

# --- D3: the docs match the installed ownership and grant ------------------
assert_contains "$(cat "${RUMAQ_README}")" "sudoers/rumaq-deploy" \
    "the rumaq README names the installed grant"
assert_not_contains "$(cat "${RUMAQ_README}")" "sudoers/rumaq-scraper-deploy" \
    "the rumaq README does not name the retired grant as installed"
assert_contains "$(cat "${RUMAQ_README}")" "/srv/rumaq-scraper\` (service user" \
    "the rumaq README names the service user as the code tree's owner"
assert_not_contains "$(cat "${ACCESS}")" "legacy website rsync" \
    "ACCESS does not claim the unprivileged rsync is a grant"

# --- D4: no duplicated README paragraph, no duplicated DEPLOY step number ---
assert_eq "$(grep -c "Each project's \`manifest\` is its entire contract" "${REPO_UNDER_TEST}/README.md")" \
    "1" "the README states the manifest contract once"
assert_contains "$(cat "${DEPLOY}")" "7. Only then point each project's deploy" \
    "DEPLOY numbers the project switch after the first apply"
assert_not_contains "$(cat "${DEPLOY}")" "6. Only then point" \
    "DEPLOY has no second step six"
assert_contains "$(cat "${REPO_UNDER_TEST}/homepage/manifest")" "legacy rsync" \
    "the homepage manifest names the legacy content deploy"
assert_contains "$(cat "${REPO_UNDER_TEST}/homepage/manifest")" "is not a writer" \
    "the homepage manifest states the legacy rsync is not a writer"

# --- D9: the homepage target has no deploy-identity writer ----------------
# A1: the docs, the contract and the manifest's dir row must tell the same
# story. The first apply converges the legacy 2775 tree to root:root 0755; from
# then on only vps-deploy writes it, and the retired rsync fails closed.
assert_contains "$(cat "${ACCESS}")" "root:root 0755" \
    "ACCESS states the post-apply homepage target posture"
assert_contains "$(cat "${ACCESS}")" "fails closed" \
    "ACCESS states the legacy homepage rsync fails closed"
assert_contains "$(cat "${DEPLOY}")" 'root:root` 755' \
    "DEPLOY's per-app table states the homepage target owner and mode"
assert_contains "$(cat "${RESOURCES}")" 'root:root` 0755' \
    "RESOURCES states the homepage target owner and mode"
assert_contains "$(cat "${REPO_UNDER_TEST}/homepage/README.md")" "not a writer" \
    "the homepage README states the legacy rsync is not a writer"
assert_contains "$(cat "${REPO_UNDER_TEST}/homepage/deploy.conf")" "target_mode=755" \
    "the homepage contract declares mode 755"
assert_contains "$(cat "${REPO_UNDER_TEST}/homepage/manifest")" "dir|/srv/homepage|root|root|755" \
    "the homepage manifest declares the same root-owned target"

# --- D5: the gunbatte unit is a render row ---------------------------------
assert_contains "$(cat "${RUNBOOK}")" "gunbatte.service is a \`render\`" \
    "the runbook calls the gunbatte unit a render row"
assert_contains "$(cat "${REPO_UNDER_TEST}/gunbatte/README.md")" "it is a \`render\` row" \
    "the gunbatte README calls its unit a render row"

# --- D7: one env template, and it is not a working URL --------------------
assert_file_exists "${REPO_UNDER_TEST}/rumaq/env/scraper.env.example"
assert_no_file "${REPO_UNDER_TEST}/rumaq/env/render.env.example"
assert_no_file "${REPO_UNDER_TEST}/rumaq/bin/rumaq-scraper-ingest-url"
assert_contains "$(cat "${REPO_UNDER_TEST}/rumaq/env/scraper.env.example")" "RUMAQ_INGEST_URL=CHANGE_ME" \
    "the single scraper template ships CHANGE_ME, not a URL"
assert_contains "$(cat "${RUMAQ_MANIFEST}")" "env|/etc/rumaq/scraper.env" \
    "rumaq declares the single operator-owned env file"
assert_contains "$(cat "${RUMAQ_MANIFEST}")" "dir|/etc/rumaq|root|root|750" \
    "rumaq declares the root-only config directory"
assert_contains "$(cat "${RUMAQ_MANIFEST}")" "requires|RUMAQ_INGEST_URL" \
    "rumaq requires the operator-owned ingest URL"
assert_contains "$(cat "${RUNBOOK}")" "A template value is not a production value" \
    "the runbook checks for template values, not only file modes"

# --- D10: the single file is the documented path everywhere ----------------
for doc in "${ACCESS}" "${RESOURCES}" "${DEPLOY}" "${RUNBOOK}" "${RUMAQ_README}"; do
    assert_contains "$(cat "${doc}")" "/etc/rumaq/scraper.env" \
        "$(basename "${doc}") names the single RumaQ env file"
done
# shellcheck disable=SC2016  # backticks below are literal markdown, not substitution
assert_contains "$(cat "${REPO_UNDER_TEST}/README.md")" '`/etc/rumaq/scraper.env`' \
    "the README secrets table names the single RumaQ env file"
assert_contains "$(cat "${ACCESS}")" "one-time owner action" \
    "ACCESS states the owner moves the live file at cutover"
assert_contains "$(cat "${DEPLOY}")" "move that file" \
    "DEPLOY states the cutover move"
assert_contains "$(cat "${RUNBOOK}")" "MOVE that" \
    "the runbook moves the live file, not the template"
assert_contains "$(cat "${RUNBOOK}")" \
    "sudo ln -s /etc/rumaq/scraper.env /etc/rumaq-scraper/env" \
    "the runbook bridges the old env path before the apply"
assert_contains "$(cat "${RUNBOOK}")" "If the apply aborts after the move" \
    "the runbook documents the failed-cutover branch"
assert_contains "$(cat "${RUNBOOK}")" "Keep the bridge in place while rollback runs" \
    "the runbook keeps the bridge through rollback"
assert_contains "$(cat "${RUNBOOK}")" "expected 3 EnvironmentFile lines" \
    "the runbook asserts the exact unit count"
assert_contains "$(cat "${RUNBOOK}")" "a unit still names /etc/rumaq-scraper/" \
    "the runbook rejects a unit that still names the old path"
assert_not_contains "$(cat "${RUNBOOK}")" "remove it in a root session" \
    "the runbook never hand-deletes a hash-mismatched render.env"
assert_contains "$(cat "${RUMAQ_README}")" "No helper rewrites" \
    "the rumaq README states no helper rewrites the file"
# shellcheck disable=SC2016  # the pipe table cell is literal markdown
assert_not_contains "$(cat "${RESOURCES}")" '| `rumaq-scraper-ingest-url` |' \
    "the resource table no longer lists the retired helper"
# shellcheck disable=SC2016  # the pipe table cell is literal markdown
assert_not_contains "$(cat "${RESOURCES}")" '| `/etc/rumaq-scraper/render.env` |' \
    "the resource table no longer lists the retired render.env"
assert_contains "$(cat "${RUMAQ_MANIFEST}")" \
    'retire|/etc/rumaq-scraper/render.env|4cfcf661ae0acc9d075c5b77464cd7031b40110a870b44d0050b2911ef225561' \
    "the manifest pins the live render.env bytes"
assert_contains "$(cat "${RUMAQ_MANIFEST}")" \
    'retire|/usr/local/sbin/rumaq-scraper-ingest-url|db220c16b94eddb6ec1f7e5cecbec4acf4d9987f7c7b677e48d8419ddaca06f4' \
    "the manifest pins the live helper bytes"

# --- D8: env is an operator-owned directive, not an artifact validator -----
assert_contains "$(cat "${REPO_UNDER_TEST}/kajianq/manifest")" "operator-owned bytes, not an artifact" \
    "the manifest grammar forbids an artifact env row"
assert_not_contains "$(cat "${REPO_UNDER_TEST}/kajianq/manifest")" "/etc/*/env -> env" \
    "the manifest grammar documents no dead env derivation"

finish
