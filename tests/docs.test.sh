#!/usr/bin/env bash
# tests/docs.test.sh
#
# Invariant under test: the docs are an index of the repository, not prose that
# can drift. The inventory tables parse and name valid owners and existing
# paths; every app's manifest, contract, identity and sudoers fragment agree;
# the runbook keeps the env-cutover order that makes it safe; and no document
# narrates history or repeats a rule another document owns. Line budgets keep
# the set compact, and every relative markdown link resolves.

set -uo pipefail
# shellcheck disable=SC2119
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

ROOT="${REPO_UNDER_TEST}"
DOCS="${ROOT}/docs"
README="${ROOT}/README.md"
AGENTS="${ROOT}/AGENTS.md"
APPLIER="${DOCS}/APPLIER.md"
ACCESS="${DOCS}/ACCESS.md"
DEPLOY="${DOCS}/DEPLOY.md"
RESOURCES="${DOCS}/RESOURCES.md"
RUNBOOK="${ROOT}/runbook/BOOTSTRAP.md"
OWNERS="${ROOT}/CODEOWNERS"
APPS="homepage gunbatte rumaq kajianq"

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "${s}"
}

section() { awk -v h="$2" '$0 == h {f=1; next} f && /^## / {exit} f' "$1"; }
count_in() { grep -c -- "$2" "$1" 2>/dev/null || true; }
line_of() { grep -n -m1 -- "$2" "$1" | cut -d: -f1; }
flat() { tr '\n' ' ' <"$1"; }
flat_all() { awk '{ gsub(/[[:space:]]+/, " "); printf "%s ", $0 }' "$@" | tr -s '[:space:]' ' '; }

# --- required documents and the compact line budgets ----------------------
for f in "${README}" "${AGENTS}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" \
    "${RESOURCES}" "${RUNBOOK}" "${OWNERS}" \
    "${ROOT}/vps/README.md" "${ROOT}/ops/README.md" "${ROOT}/host/README.md"; do
    assert_file_exists "${f}"
done
for app in ${APPS}; do
    assert_file_exists "${ROOT}/${app}/README.md"
done

assert_max_lines() {
    local file="$1" max="$2" lines
    lines="$(wc -l <"${file}")"
    if [ "${lines}" -le "${max}" ]; then ok; else
        bad "$(basename "${file}") is ${lines} lines (budget ${max})"
    fi
}
assert_max_lines "${README}" 90
assert_max_lines "${AGENTS}" 100
assert_max_lines "${APPLIER}" 150
assert_max_lines "${ACCESS}" 150
assert_max_lines "${DEPLOY}" 150
assert_max_lines "${RESOURCES}" 200
assert_max_lines "${RUNBOOK}" 260
for app in ${APPS}; do assert_max_lines "${ROOT}/${app}/README.md" 35; done
for dir in vps ops host; do assert_max_lines "${ROOT}/${dir}/README.md" 25; done

# --- no historical narration --------------------------------------------
HISTORY='phase[ -][0-9]|no longer|used to be|migration fidelity|at the time of migration|were not read when|has since|retired this phase|previously'
for doc in "${README}" "${AGENTS}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" \
    "${RESOURCES}" "${RUNBOOK}" "${ROOT}"/*/README.md; do
    if grep -inE "${HISTORY}" "${doc}" >/dev/null; then
        bad "historical phrasing in $(basename "$(dirname "${doc}")")/$(basename "${doc}")"
    else ok; fi
done

# --- each rule has exactly one owner document ---------------------------
assert_eq "$(flat "${README}" | grep -o 'A merged pull request is the deploy' | wc -l)" "1" \
    "the README states the merge-is-deploy rule once"
assert_eq "$(flat_all "${README}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" | grep -o 'A merged pull request is the deploy' | wc -l)" "1" \
    "no other document repeats the merge-is-deploy rule"
assert_eq "$(flat_all "${README}" "${AGENTS}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" "${RESOURCES}" "${RUNBOOK}" "${ROOT}"/*/README.md | grep -o 'A secret never enters the repository' | wc -l)" "1" \
    "the secret rule lives in AGENTS.md only"
assert_eq "$(flat_all "${README}" "${AGENTS}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" "${RESOURCES}" "${RUNBOOK}" "${ROOT}"/*/README.md | grep -o 'One identity per app' | wc -l)" "1" \
    "the one-identity-per-app rule lives in ACCESS.md only"
assert_eq "$(flat_all "${README}" "${AGENTS}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" "${RESOURCES}" "${RUNBOOK}" | grep -o 'timer fetches' | wc -l)" "1" \
    "only the README says the timer fetches a merge"
for doc in "${README}" "${AGENTS}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" "${RESOURCES}" "${RUNBOOK}" "${ROOT}"/*/README.md; do
    assert_not_contains "$(cat "${doc}")" "never commit" "$(basename "${doc}") has no repeated secret imperative"
done

# --- Resources table: header, count, owners, config paths ----------------
RES_HDR='| Resource | Kind | Address / path | Owner | Config path in this repo | Notes |'
assert_contains "$(section "${RESOURCES}" '## Resources' | grep '^|' | head -1)" "${RES_HDR}" \
    "the Resources table keeps its six columns"
resource_rows=0
while IFS= read -r row; do
    case "${row}" in '| ---'*) continue ;; esac
    IFS='|' read -r _ resource _kind _address owner config _notes _ <<<"${row}"
    resource="$(trim "${resource}")"
    [ -n "${resource}" ] || continue
    resource_rows=$((resource_rows + 1))
    case "$(trim "${owner}")" in
        kajianq | homepage | gunbatte | rumaq | host | vps | ops) ok ;;
        *) bad "resource '${resource}' has no valid Owner" ;;
    esac
    config="$(trim "${config}" | tr -d '`')"
    if [ -n "${config}" ] && [ -e "${ROOT}/${config}" ]; then ok; else
        bad "resource '${resource}' config path '${config}' does not exist"
    fi
done < <(section "${RESOURCES}" '## Resources' | grep '^|' | awk 'NR>2')
assert_eq "${resource_rows}" "65" "the Resources table keeps every row"

# --- Applications table: header, count, owners, repos, config paths ------
APP_HDR='| App | Subdomain(s) | Served from | Backend | Owner | Config path |'
assert_contains "$(section "${RESOURCES}" '## Applications' | grep '^|' | head -1)" "${APP_HDR}" \
    "the Applications table keeps its columns"
app_rows=0
while IFS= read -r row; do
    case "${row}" in '| ---'*) continue ;; esac
    IFS='|' read -r _ app _ _ _ owner config _ <<<"${row}"
    app="$(trim "${app}")"
    [ -n "${app}" ] || continue
    app_rows=$((app_rows + 1))
    case "$(trim "${owner}")" in
        kajianq | homepage | gunbatte | rumaq) ok ;;
        *) bad "application '${app}' has no project Owner" ;;
    esac
    assert_contains "${app}" "https://github.com/ahaqqu/" "application '${app}' links its repository"
    config="$(trim "${config}" | tr -d '`')"
    [ -e "${ROOT}/${config}" ] || bad "application '${app}' config path '${config}' is missing"
done < <(section "${RESOURCES}" '## Applications' | grep '^|' | awk 'NR>2')
assert_eq "${app_rows}" "4" "the Applications table lists every app"

# --- DNS table: header, count, owners, doctor agreement ------------------
DNS_HDR='| Name | Type | Target | Proxy | Serves | Owner |'
assert_contains "$(section "${RESOURCES}" '## DNS' | grep '^|' | head -1)" "${DNS_HDR}" \
    "the DNS table keeps its columns"
dns_rows=0
while IFS= read -r row; do
    case "${row}" in '| ---'*) continue ;; esac
    IFS='|' read -r _ name _ _ _ _ owner _ <<<"${row}"
    name="$(trim "${name}" | tr -d '`')"
    [ -n "${name}" ] || continue
    dns_rows=$((dns_rows + 1))
    assert_contains "$(cat "${ROOT}/ops/doctor.sh")" "${name}" "the doctor resolves ${name}"
    case "$(trim "${owner}")" in
        kajianq | homepage | gunbatte | rumaq | host) ok ;;
        *) bad "DNS record '${name}' has no valid Owner" ;;
    esac
done < <(section "${RESOURCES}" '## DNS' | grep '^|' | awk 'NR>2')
assert_eq "${dns_rows}" "7" "the DNS table keeps every zone record"
for var in DOCTOR_DNS_DIRECT DOCTOR_DNS_RESOLVED; do
    assert_contains "$(cat "${ROOT}/ops/doctor.sh")" "${var}" "the doctor defines ${var}"
done

# --- root-only env table and the single RumaQ path ----------------------
ENV_HDR='| File | Read by | Holds |'
assert_contains "$(section "${RESOURCES}" '## Root-only env files' | grep '^|' | head -1)" "${ENV_HDR}" \
    "the env table keeps its columns"
while IFS= read -r row; do
    case "${row}" in '| ---'*) continue ;; esac
    IFS='|' read -r _ file _ _ <<<"${row}"
    file="$(trim "${file}" | tr -d '`')"
    case "${file}" in /etc/*) ok ;; *) bad "env table entry '${file}' is not an absolute /etc path" ;; esac
done < <(section "${RESOURCES}" '## Root-only env files' | grep '^|' | awk 'NR>2')
for doc in "${README}" "${ACCESS}" "${RUNBOOK}" "${ROOT}/rumaq/README.md" "${RESOURCES}"; do
    assert_contains "$(cat "${doc}")" "/etc/rumaq/scraper.env" \
        "$(basename "${doc}") names the single RumaQ env file"
done
assert_contains "$(cat "${ROOT}/rumaq/manifest")" "env|/etc/rumaq/scraper.env" \
    "rumaq declares the single operator-owned env file"
assert_contains "$(cat "${ROOT}/rumaq/manifest")" "requires|RUMAQ_INGEST_URL" \
    "rumaq requires the operator-owned ingest URL"
for unit in "${ROOT}"/rumaq/systemd/*.service; do
    assert_contains "$(cat "${unit}")" "EnvironmentFile=/etc/rumaq/scraper.env" \
        "$(basename "${unit}") reads the single env file"
done

# --- every project directory has a CODEOWNERS route ----------------------
for dir in kajianq homepage gunbatte rumaq host ops bin vps docs tests runbook .github; do
    assert_contains "$(cat "${OWNERS}")" "/${dir}/ @" "CODEOWNERS routes /${dir}/"
done

# --- manifest, contract, identity and grant agree per app ----------------
IDENTITIES="${ROOT}/vps/identities"
assert_file_exists "${IDENTITIES}" "the identity list exists"
declare -A APP_IDENTITY=()
identity_rows=0
while IFS='|' read -r name _group home _shell app _upload; do
    case "${name}" in '' | '#'*) continue ;; esac
    identity_rows=$((identity_rows + 1))
    APP_IDENTITY[${app}]="${name}"
    assert_contains "$(cat "${ACCESS}")" "\`${name}\`" "ACCESS names the ${app} identity ${name}"
    assert_contains "$(cat "${ACCESS}")" "${home}/.ssh/authorized_keys" \
        "ACCESS names ${name}'s authorized_keys path"
done <"${IDENTITIES}"
assert_eq "${identity_rows}" "4" "four deploy identities are declared"
assert_eq "$(awk -F'|' '$1 !~ /^#/ && NF {print $1}' "${IDENTITIES}" | sort -u | wc -l)" "4" \
    "no app shares a deploy identity"

for app in homepage gunbatte rumaq; do
    identity="${APP_IDENTITY[${app}]}"
    assert_file_exists "${ROOT}/${app}/deploy.conf"
    assert_file_exists "${ROOT}/${app}/manifest"
    assert_contains "$(cat "${ROOT}/${app}/deploy.conf")" "upload_user=${identity}" \
        "${app}'s contract accepts only ${identity}'s artifact"
    assert_contains "$(cat "${DEPLOY}")" "vps-deploy ${app}" "DEPLOY documents ${app}'s helper"
    assert_contains "$(cat "${ACCESS}")" "vps-deploy ${app}" "ACCESS documents ${app}'s helper"
    for verb in start stop restart status; do
        assert_contains "$(cat "${DEPLOY}")" "vps-deploy ${app} ${verb}" "DEPLOY documents ${app} ${verb}"
        assert_contains "$(cat "${ACCESS}")" "vps-deploy ${app} ${verb}" "ACCESS documents ${app} ${verb}"
    done
    file="${ROOT}/${app}/sudoers/${identity}"
    assert_file_exists "${file}" "${app}'s grant is named for ${identity}"
    assert_contains "$(cat "${file}")" "${identity} ALL=(root) NOPASSWD:" "${identity} is the only grantee"
    assert_contains "$(cat "${file}")" "vps-deploy ${app} --rollback" "${identity} may roll back ${app}"
    assert_eq "$(grep -cE "/usr/local/sbin/vps-deploy ${app} (start|stop|restart|status)," "${file}")" \
        "4" "${identity} carries exactly four verb lines"
    assert_contains "$(cat "${file}")" "/usr/sbin/nginx -t" "${identity} carries the nginx diagnostic"
    assert_contains "$(cat "${file}")" "/usr/bin/certbot certificates" "${identity} carries the certbot diagnostic"
    assert_not_contains "$(cat "${file}")" "NOPASSWD: ALL" "${identity} has no blanket grant"
    for other in homepage gunbatte rumaq; do
        [ "${other}" = "${app}" ] && continue
        assert_not_contains "$(cat "${file}")" "vps-deploy ${other}" \
            "${identity} grants no ${other} helper"
    done
done

# KajianQ keeps its legacy identity and has no vps-deploy contract or grant.
assert_no_file "${ROOT}/kajianq/deploy.conf"
assert_contains "$(cat "${ACCESS}")" "kajianq-deploy" "ACCESS names the legacy identity"
assert_contains "$(cat "${ACCESS}")" "no \`vps-deploy\`" "ACCESS states KajianQ has no vps-deploy"
assert_not_contains "$(cat "${ROOT}/kajianq/sudoers/kajianq-deploy")" "vps-deploy" \
    "KajianQ's grant names no vps-deploy"
for cmd in "systemctl restart kajianq-api.service" "systemctl start kajianq-cron.service"; do
    assert_contains "$(cat "${ROOT}/kajianq/sudoers/kajianq-deploy")" "${cmd}" \
        "KajianQ's grant carries '${cmd}'"
done

# --- service verbs: bounded, timer-refusing, PR-only --------------------
for doc in "${DEPLOY}" "${ACCESS}"; do
    assert_contains "$(cat "${doc}")" "no units" "$(basename "${doc}") keeps the no-unit refusal"
    assert_contains "$(cat "${doc}")" "PR-only" "$(basename "${doc}") keeps ingress PR-only"
done
assert_contains "$(cat "${DEPLOY}")" "refuses every" "DEPLOY keeps the timer refusal"
assert_contains "$(cat "${ACCESS}")" "a \`.timer\` is" "ACCESS keeps the timer refusal"
assert_contains "$(cat "${ACCESS}")" "rumaq-scraper.timer" "ACCESS names the live timer"
assert_contains "$(cat "${ACCESS}")" "/usr/sbin/nginx -t" "ACCESS carries the doctor diagnostic"
assert_contains "$(cat "${DEPLOY}")" "sudo -n /usr/local/sbin/vps-deploy <app> --rollback" \
    "DEPLOY carries the exact rollback command"

# --- APPLIER owns the grammar and the gates -----------------------------
# shellcheck disable=SC2016  # backticks are literal markdown
for token in '| `env` |' '| `env_example` |' '| `requires` |' '| `artifact` |' \
    '| `dir` |' '| `retire` |' '| `deploy_exec` |' '| `enable`, `enable_now`, `reset_failed` |'; do
    assert_contains "$(cat "${APPLIER}")" "${token}" "APPLIER documents the ${token} directive"
done
# shellcheck disable=SC2016  # backticks are literal markdown
for token in 'once-render' '`link`' '`sudoers`' '`config`' '`render`'; do
    assert_contains "$(cat "${APPLIER}")" "${token}" "APPLIER documents the ${token} kind"
done
assert_contains "$(cat "${APPLIER}")" "grammar is" \
    "APPLIER points at the canonical grammar"
assert_contains "$(cat "${APPLIER}")" '/var/lib/vps/' "APPLIER names the state directory"

# --- the RumaQ retirements stay pinned and out of the live inventory ----
RUMAQ_MANIFEST="${ROOT}/rumaq/manifest"
for pin in \
    'retire|/etc/sudoers.d/rumaq-scraper-deploy|' \
    'retire|/usr/local/sbin/rumaq-scraper-ingest-url|db220c16b94eddb6ec1f7e5cecbec4acf4d9987f7c7b677e48d8419ddaca06f4' \
    'retire|/etc/rumaq-scraper/render.env|4cfcf661ae0acc9d075c5b77464cd7031b40110a870b44d0050b2911ef225561'; do
    assert_contains "$(cat "${RUMAQ_MANIFEST}")" "${pin}" "rumaq/manifest keeps the pin ${pin%%|*}"
done
assert_no_file "${ROOT}/rumaq/env/render.env.example"
assert_no_file "${ROOT}/rumaq/bin/rumaq-scraper-ingest-url"
# shellcheck disable=SC2016  # literal markdown table cells
assert_not_contains "$(cat "${RESOURCES}")" '| `/etc/rumaq-scraper/render.env` |' \
    "RESOURCES lists no retired render.env"
# shellcheck disable=SC2016
assert_not_contains "$(cat "${RESOURCES}")" '| `rumaq-scraper-ingest-url` |' \
    "RESOURCES lists no retired helper"
assert_contains "$(cat "${ROOT}/rumaq/README.md")" "retire|" "rumaq's README names the retire rows"

# --- runbook: the env cutover keeps the bridge order -------------------
stop=$(line_of "${RUNBOOK}" 'systemctl stop vps-apply.timer')
move=$(line_of "${RUNBOOK}" 'mv /etc/rumaq-scraper/env /etc/rumaq/scraper.env')
link=$(line_of "${RUNBOOK}" 'ln -s /etc/rumaq/scraper.env /etc/rumaq-scraper/env')
apply=$(line_of "${RUNBOOK}" '^    sudo /usr/local/sbin/vps-apply$')
unbridge=$(line_of "${RUNBOOK}" 'rm /etc/rumaq-scraper/env')
for step in "${stop}" "${move}" "${link}" "${apply}" "${unbridge}"; do
    [ -n "${step}" ] || bad "the runbook is missing one of the cutover commands"
done
if [ -n "${stop}" ] && [ -n "${move}" ] && [ -n "${link}" ] && [ -n "${apply}" ] && [ -n "${unbridge}" ]; then
    if [ "${stop}" -lt "${move}" ] && [ "${move}" -lt "${link}" ] && [ "${link}" -lt "${apply}" ] && [ "${apply}" -lt "${unbridge}" ]; then
        ok
    else
        bad "the env cutover order is not stop-timer -> move -> bridge -> apply -> unbridge"
    fi
fi
assert_contains "$(cat "${RUNBOOK}")" "keep the bridge" "the failure branch keeps the bridge"
assert_contains "$(cat "${RUNBOOK}")" "bridge still in place" "the rollback branch needs the bridge"
assert_contains "$(cat "${RUNBOOK}")" "sudo /usr/local/sbin/vps-apply --rollback" \
    "the rollback branch carries the exact command"
assert_contains "$(cat "${RUNBOOK}")" "grep -F 'EnvironmentFile=/etc/rumaq/scraper.env'" \
    "the runbook verifies the three new EnvironmentFile lines"
assert_contains "$(cat "${RUNBOOK}")" "three lines, one per unit" \
    "the runbook requires exactly three new unit lines"
assert_contains "$(cat "${RUNBOOK}")" "SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU" \
    "the runbook pins GitHub's host-key fingerprint"

# --- relative markdown links resolve -----------------------------------
link_fail=0
while IFS= read -r doc; do
    base="$(dirname "${doc}")"
    while IFS= read -r target; do
        case "${target}" in http* | mailto:* | '#'*) continue ;; esac
        target="${target%%#*}"
        [ -n "${target}" ] || continue
        if [ ! -e "${base}/${target}" ]; then
            bad "$(basename "${doc}") links to missing '${target}'"
            link_fail=$((link_fail + 1))
        fi
    done < <(grep -oE '\]\([^)]+\)' "${doc}" | sed 's/^](//; s/)$//')
done < <(printf '%s\n' "${README}" "${AGENTS}" "${ROOT}"/docs/*.md "${ROOT}"/runbook/*.md "${ROOT}"/*/README.md)
[ "${link_fail}" -eq 0 ] && ok

# --- cross-links the docs owe each other --------------------------------
assert_contains "$(cat "${README}")" "[APPLIER](docs/APPLIER.md)" "README links APPLIER"
assert_contains "$(cat "${README}")" "](runbook/BOOTSTRAP.md)" "README links BOOTSTRAP"
assert_contains "$(cat "${README}")" "](AGENTS.md)" "README links AGENTS"
assert_contains "$(cat "${APPLIER}")" "[BOOTSTRAP](../runbook/BOOTSTRAP.md)" "APPLIER links BOOTSTRAP"
assert_contains "$(cat "${APPLIER}")" "](DEPLOY.md)" "APPLIER links DEPLOY"
assert_contains "$(cat "${ACCESS}")" "[RESOURCES](RESOURCES.md)" "ACCESS links RESOURCES"
assert_contains "$(cat "${ACCESS}")" "[DEPLOY](DEPLOY.md)" "ACCESS links DEPLOY"
assert_contains "$(cat "${DEPLOY}")" "[RESOURCES § Shared](RESOURCES.md#shared-bun-chromium-postgres)" \
    "DEPLOY links the shared-resource rules"
assert_contains "$(cat "${DEPLOY}")" "[ACCESS](ACCESS.md)" "DEPLOY links ACCESS"
assert_contains "$(cat "${RESOURCES}")" "[APPLIER](APPLIER.md)" "RESOURCES links APPLIER"

# --- every app README links its repository, workflow and the docs ------
for app in homepage gunbatte rumaq kajianq; do
    readme="${ROOT}/${app}/README.md"
    case "${app}" in
        homepage) repo='https://github.com/ahaqqu/homepage'; wf='deploy.yml' ;;
        gunbatte) repo='https://github.com/ahaqqu/gunbatte'; wf='deploy.yml' ;;
        rumaq) repo='https://github.com/ahaqqu/RumaQ'; wf='deploy.yml' ;;
        kajianq) repo='https://github.com/ahaqqu/KajianQ'; wf='deploy-vps.yml' ;;
    esac
    assert_contains "$(cat "${readme}")" "${repo}" "${app}'s README links its repository"
    assert_contains "$(cat "${readme}")" ".github/workflows/${wf}" "${app}'s README links its workflow"
    assert_contains "$(cat "${readme}")" "manifest" "${app}'s README names its manifest"
    assert_contains "$(cat "${readme}")" "../docs/APPLIER.md" "${app}'s README links APPLIER"
done

finish
