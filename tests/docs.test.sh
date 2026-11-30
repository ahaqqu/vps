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
APPS="homepage gunbatte rumaq kajianq dokumenq autq autq-staging"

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
# ACCESS carries two AutQ deploy identities and their grants.
assert_max_lines "${ACCESS}" 190
# DEPLOY.md carries a stage per step plus a value per app, so its budget tracks
# the number of components being deployed rather than the number of documents;
# each new app in the table costs a column and a paragraph.
assert_max_lines "${DEPLOY}" 200
# RESOURCES carries two AutQ instances (production + staging rows), so its
# budget tracks the doubled inventory like DEPLOY's tracks app columns.
# It also carries RumaQ v2's rows (units, accounts, env files).
assert_max_lines "${RESOURCES}" 250
# 353: step 4's cross-database CONNECT proof and its conditional (the #58 reviews, C1).
# V2's § 10 steps 4-6 add 36 more lines: 389 (vps #54).
assert_max_lines "${RUNBOOK}" 389
for app in ${APPS}; do
    [ "${app}" = dokumenq ] && continue   # budgeted below: carries the bring-up + migration runbook
    [ "${app}" = autq ] && continue       # budgeted below: carries both instances' bring-up
    [ "${app}" = rumaq ] && continue      # budgeted below: carries the v2 units
    assert_max_lines "${ROOT}/${app}/README.md" 35
done
assert_max_lines "${ROOT}/dokumenq/README.md" 45
assert_max_lines "${ROOT}/rumaq/README.md" 36
assert_max_lines "${ROOT}/autq/README.md" 50
for dir in vps ops host; do assert_max_lines "${ROOT}/${dir}/README.md" 25; done

# --- no historical narration --------------------------------------------
HISTORY='phase[ -][0-9]|no longer|used to|migration fidelity|at the time of migration|were not read when|has since|formerly|previously'
for doc in "${README}" "${AGENTS}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" \
    "${RESOURCES}" "${RUNBOOK}" "${ROOT}"/*/README.md; do
    if grep -inE "${HISTORY}" "${doc}" >/dev/null; then
        bad "historical phrasing in $(basename "$(dirname "${doc}")")/$(basename "${doc}")"
    else ok; fi
done
# Stricter outside the runbook: there "old path/units" and "was installed"
# describe the live cutover, not a past state of the documentation.
PAST='\b(was|were)\b|\bold\b|\bretired this\b'
for doc in "${README}" "${AGENTS}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" \
    "${RESOURCES}" "${ROOT}"/*/README.md; do
    if grep -inE "${PAST}" "${doc}" >/dev/null; then
        bad "past-tense/history wording in $(basename "${doc}")"
    else ok; fi
done
# The certbot-TLS rule belongs to RESOURCES and the two in-place app READMEs.
assert_eq "$(flat_all "${README}" "${APPLIER}" "${ACCESS}" "${DEPLOY}" "${RESOURCES}" "${ROOT}/homepage/README.md" "${ROOT}/gunbatte/README.md" | grep -oE 'certbot owns (the|its) TLS half' | wc -l)" "3" \
    "certbot-TLS is stated by its owner and the two in-place apps only"
assert_not_contains "$(cat "${README}")" "certbot owns the TLS half" "README links the TLS rule"
assert_not_contains "$(cat "${DEPLOY}")" "certbot owns the TLS half" "DEPLOY links the TLS rule"
# The homepage target posture belongs to DEPLOY and homepage's README.
assert_eq "$(flat_all "${DEPLOY}" "${ROOT}/homepage/README.md" | grep -oF "is \`root:root 0755\`"  | wc -l)" "2" \
    "the homepage posture is stated by DEPLOY and homepage only"
assert_not_contains "$(cat "${ACCESS}")" "is \`root:root 0755\`" "ACCESS links the homepage posture"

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
assert_contains "$(section "${RESOURCES}" '## Resources' | grep -m1 '^|')" "${RES_HDR}" \
    "the Resources table keeps its six columns"
resource_rows=0
while IFS= read -r row; do
    case "${row}" in '| ---'*) continue ;; esac
    IFS='|' read -r _ resource _kind _address owner config _notes _ <<<"${row}"
    resource="$(trim "${resource}")"
    [ -n "${resource}" ] || continue
    resource_rows=$((resource_rows + 1))
    case "$(trim "${owner}")" in
        kajianq | homepage | gunbatte | rumaq | dokumenq | autq | autq-staging | host | vps | ops) ok ;;
        *) bad "resource '${resource}' has no valid Owner" ;;
    esac
    config="$(trim "${config}" | tr -d '`')"
    if [ -n "${config}" ] && [ -e "${ROOT}/${config}" ]; then ok; else
        bad "resource '${resource}' config path '${config}' does not exist"
    fi
done < <(section "${RESOURCES}" '## Resources' | grep '^|' | awk 'NR>2')
assert_eq "${resource_rows}" "103" "the Resources table keeps every row"

# --- Applications table: header, count, owners, repos, config paths ------
APP_HDR='| App | Subdomain(s) | Served from | Backend | Owner | Config path |'
assert_contains "$(section "${RESOURCES}" '## Applications' | grep -m1 '^|')" "${APP_HDR}" \
    "the Applications table keeps its columns"
app_rows=0
while IFS= read -r row; do
    case "${row}" in '| ---'*) continue ;; esac
    IFS='|' read -r _ app _ _ _ owner config _ <<<"${row}"
    app="$(trim "${app}")"
    [ -n "${app}" ] || continue
    app_rows=$((app_rows + 1))
    case "$(trim "${owner}")" in
        kajianq | homepage | gunbatte | rumaq | dokumenq | autq | autq-staging) ok ;;
        *) bad "application '${app}' has no project Owner" ;;
    esac
    assert_contains "${app}" "https://github.com/ahaqqu/" "application '${app}' links its repository"
    config="$(trim "${config}" | tr -d '`')"
    [ -e "${ROOT}/${config}" ] || bad "application '${app}' config path '${config}' is missing"
done < <(section "${RESOURCES}" '## Applications' | grep '^|' | awk 'NR>2')
assert_eq "${app_rows}" "7" "the Applications table lists every app"

# --- DNS table: header, count, owners, doctor agreement ------------------
DNS_HDR='| Name | Type | Target | Proxy | Serves | Owner |'
assert_contains "$(section "${RESOURCES}" '## DNS' | grep -m1 '^|')" "${DNS_HDR}" \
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
        kajianq | homepage | gunbatte | rumaq | dokumenq | autq | autq-staging | host) ok ;;
        *) bad "DNS record '${name}' has no valid Owner" ;;
    esac
done < <(section "${RESOURCES}" '## DNS' | grep '^|' | awk 'NR>2')
assert_eq "${dns_rows}" "12" "the DNS table keeps every zone record"
for var in DOCTOR_DNS_DIRECT DOCTOR_DNS_RESOLVED; do
    assert_contains "$(cat "${ROOT}/ops/doctor.sh")" "${var}" "the doctor defines ${var}"
done

# --- root-only env table and the single RumaQ path ----------------------
ENV_HDR='| File | Read by | Holds |'
assert_contains "$(section "${RESOURCES}" '## Root-only env files' | grep -m1 '^|')" "${ENV_HDR}" \
    "the env table keeps its columns"
env_rows=0
while IFS= read -r row; do
    case "${row}" in '| ---'*) continue ;; esac
    IFS='|' read -r _ file _ _ <<<"${row}"
    file="$(trim "${file}" | tr -d '`')"
    [ -n "${file}" ] || continue
    env_rows=$((env_rows + 1))
    case "${file}" in /etc/*) ok ;; *) bad "env table entry '${file}' is not an absolute /etc path" ;; esac
done < <(section "${RESOURCES}" '## Root-only env files' | grep '^|' | awk 'NR>2')
assert_eq "${env_rows}" "16" "the env table lists every root-only file"
for doc in "${README}" "${ACCESS}" "${RUNBOOK}" "${ROOT}/rumaq/README.md" "${RESOURCES}"; do
    assert_contains "$(cat "${doc}")" "/etc/rumaq/scraper.env" \
        "$(basename "${doc}") names the single RumaQ env file"
done
assert_contains "$(cat "${ROOT}/rumaq/manifest")" "env|/etc/rumaq/scraper.env" \
    "rumaq declares the single operator-owned env file"
assert_contains "$(cat "${ROOT}/rumaq/manifest")" "requires|RUMAQ_INGEST_URL" \
    "rumaq requires the operator-owned ingest URL"
for unit in rumaq-scraper rumaq-scraper-agent rumaq-scraper-selfcheck; do
    assert_contains "$(cat "${ROOT}/rumaq/systemd/${unit}.service")" "EnvironmentFile=/etc/rumaq/scraper.env" \
        "${unit}.service reads the scraper env file"
done

# --- every project directory has a CODEOWNERS route ----------------------
for dir in kajianq homepage gunbatte rumaq dokumenq autq autq-staging host ops bin vps docs tests runbook .github; do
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
assert_eq "${identity_rows}" "8" "eight deploy identities are declared"
assert_eq "$(awk -F'|' '$1 !~ /^#/ && NF {print $1}' "${IDENTITIES}" | sort -u | wc -l)" "8" \
    "no app shares a deploy identity"

for app in homepage gunbatte rumaq dokumenq autq autq-staging; do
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
    assert_eq "$(grep -cE '^[^#].* ALL=\(root\) NOPASSWD:' "${file}")" "1" \
        "${identity} has exactly one grantee line"
    assert_not_contains "$(cat "${file}")" "kajianq-deploy ALL=" \
        "${identity} cannot borrow the shared account's grant"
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

# Every sudoers destination a manifest installs is named in ACCESS.
sudoers_destinations=0
while IFS='|' read -r _project kind _src dst _rest; do
    [ "${kind}" = "sudoers" ] || continue
    sudoers_destinations=$((sudoers_destinations + 1))
    assert_contains "$(cat "${ACCESS}")" "${dst}" "ACCESS documents the sudoers destination ${dst}"
done < <(awk -F'|' '$1 == "artifact" && $2 == "sudoers"' "${ROOT}"/*/manifest)
assert_eq "${sudoers_destinations}" "8" "eight sudoers fragments are installed"

# KajianQ's deploy: the shared contract is installed and the helper is granted,
# so the helper owns the swap and the API restart.
assert_file_exists "${ROOT}/kajianq/deploy.conf"
KJ_CONF="${ROOT}/kajianq/deploy.conf"
assert_contains "$(cat "${KJ_CONF}")" "target_dir=/srv/kajianq" \
    "KajianQ's contract names its target"
assert_contains "$(cat "${KJ_CONF}")" "units=kajianq-api.service" \
    "KajianQ's contract names its API unit"
assert_contains "$(cat "${KJ_CONF}")" "health_url=https://kajianq.ahaqqu.com/v1/health" \
    "KajianQ's contract names its health URL"
assert_contains "$(cat "${KJ_CONF}")" "health_retries=30" \
    "KajianQ's contract sets its retry count"
assert_contains "$(cat "${KJ_CONF}")" "staging_dir=/srv/kajianq.vps-staging" \
    "KajianQ's contract names its staging tree"
assert_contains "$(cat "${KJ_CONF}")" "upload_user=kajianq-deploy" \
    "KajianQ's contract accepts only its deploy identity's artifact"
assert_contains "$(cat "${ROOT}/kajianq/manifest")" \
    "artifact|config|deploy.conf|/etc/vps/deploy/kajianq.conf|root|root|600|deploy" \
    "the manifest installs the contract root-only"
# shellcheck disable=SC2016  # the needle is literal test source, not an expansion
assert_contains "$(cat "${ROOT}/tests/deploy-apps.test.sh")" \
    'assert_file_exists "${ROOT}/etc/vps/deploy/kajianq.conf"' \
    "the applier suite asserts the KajianQ contract installs"

KJ_GRANT="${ROOT}/kajianq/sudoers/kajianq-deploy"
assert_contains "$(cat "${ACCESS}")" "kajianq-deploy" "ACCESS names the deploy identity"
assert_contains "$(cat "${ACCESS}")" "vps-deploy kajianq --rollback" \
    "ACCESS carries KajianQ's rollback command"
for verb in start stop restart status; do
    assert_contains "$(cat "${ACCESS}")" "vps-deploy kajianq ${verb}" \
        "ACCESS carries KajianQ ${verb}"
done
assert_not_contains "$(cat "${ACCESS}")" "systemctl restart kajianq-api.service" \
    "ACCESS carries no raw API restart for the deploy identity"
assert_contains "$(cat "${ACCESS}")" "the post-swap cron proof" \
    "ACCESS names the cron start as the post-swap proof"
assert_not_contains "$(cat "${ACCESS}")" "no \`vps-deploy\`" \
    "ACCESS no longer says KajianQ has no vps-deploy"
assert_contains "$(cat "${KJ_GRANT}")" "kajianq-deploy ALL=(root) NOPASSWD:" \
    "KajianQ's grant names the deploy identity"
# The rule is exactly nine comma-separated commands, in this order: normalising
# the continuations is the only way to compare the whole list, so a dropped,
# added or reordered entry fails here. The helper owns the API restart, so no
# raw `systemctl restart` entry exists.
kj_expected="/usr/local/sbin/vps-deploy kajianq
/usr/local/sbin/vps-deploy kajianq --rollback
/usr/local/sbin/vps-deploy kajianq start
/usr/local/sbin/vps-deploy kajianq stop
/usr/local/sbin/vps-deploy kajianq restart
/usr/local/sbin/vps-deploy kajianq status
/usr/bin/systemctl start kajianq-cron.service
/usr/sbin/nginx -t
/usr/bin/certbot certificates"
kj_rule="$(sed -n '/ALL=(root) NOPASSWD:/,$p' "${KJ_GRANT}" | tr -d '\\\n')"
assert_eq "$(printf '%s\n' "${kj_rule#*NOPASSWD: }" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" \
    "${kj_expected}" "KajianQ's grant carries exactly the nine commands, in order"
assert_not_contains "$(cat "${KJ_GRANT}")" "systemctl restart kajianq-api.service" \
    "KajianQ's grant carries no raw API restart"
for word in bridge legacy "still ships with rsync"; do
    assert_not_contains "$(cat "${KJ_GRANT}")" "${word}" \
        "KajianQ's grant states no '${word}' wording"
    assert_not_contains "$(cat "${KJ_CONF}")" "${word}" \
        "KajianQ's contract states no '${word}' wording"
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
for app in homepage gunbatte rumaq; do
    assert_contains "$(cat "${ACCESS}")" "vps-deploy ${app} --rollback" \
        "ACCESS carries ${app}'s exact rollback command"
done

# --- APPLIER owns the grammar and the gates -----------------------------
# shellcheck disable=SC2016  # backticks are literal markdown
for token in '| `env` |' '| `env_example` |' '| `requires` |' '| `artifact` |' \
    '| `dir` |' '| `retire` |' '| `deploy_exec` |' '| `enable`, `enable_now`, `disable_now`, `reset_failed` |'; do
    assert_contains "$(cat "${APPLIER}")" "${token}" "APPLIER documents the ${token} directive"
done
# shellcheck disable=SC2016  # backticks are literal markdown
for token in 'once-render' '`link`' '`sudoers`' '`config`' '`render`'; do
    assert_contains "$(cat "${APPLIER}")" "${token}" "APPLIER documents the ${token} kind"
done
assert_contains "$(cat "${APPLIER}")" "defines the grammar" \
    "APPLIER owns the documented grammar"
assert_contains "$(cat "${APPLIER}")" '/var/lib/vps/' "APPLIER names the state directory"
assert_contains "$(cat "${APPLIER}")" "applied set is authoritative" \
    "APPLIER states that the applied set is authoritative"
assert_contains "$(cat "${APPLIER}")" "removed and journaled" \
    "APPLIER says a vanished destination is removed and journaled"
assert_contains "$(cat "${APPLIER}")" "unit is disabled" \
    "APPLIER says a vanished enable row disables the unit"

# The manifest header cites APPLIER instead of calling itself canonical.
assert_contains "$(cat "${ROOT}/kajianq/manifest")" "docs/APPLIER.md" \
    "kajianq/manifest points at the documented grammar"
assert_not_contains "$(cat "${ROOT}/kajianq/manifest")" "canonical description" \
    "kajianq/manifest no longer calls itself canonical"
assert_not_contains "$(cat "${ROOT}/kajianq/manifest")" "README.md links to it" \
    "kajianq/manifest makes no stale README claim"

# --- the shared gate's posture ------------------------------------------
for row in 'dir|/srv/vps-ops|root|root|755' \
    'artifact|config|doctor.sh|/srv/vps-ops/doctor.sh|root|root|755|shell'; do
    assert_contains "$(cat "${ROOT}/ops/manifest")" "${row}" \
        "ops/manifest keeps the row ${row%%|*}"
done
assert_contains "$(cat "${ROOT}/ops/manifest")" "docs/DEPLOY.md § \`/srv/vps-ops\`" \
    "ops/manifest points at the DEPLOY section"
assert_contains "$(cat "${DEPLOY}")" "## \`/srv/vps-ops\`" "DEPLOY carries the shared-gate section"
assert_contains "$(cat "${DEPLOY}")" "stat -c '%U:%G %a' /srv/vps-ops /srv/vps-ops/doctor.sh" \
    "DEPLOY carries the shared gate's stat check"
assert_contains "$(cat "${DEPLOY}")" "dir|/srv/vps-ops|root|root|755" \
    "DEPLOY states the directory row"
assert_contains "$(cat "${DEPLOY}")" "artifact|config|doctor.sh|/srv/vps-ops/doctor.sh|root|root|755|shell" \
    "DEPLOY states the file row"
assert_contains "$(cat "${ROOT}/ops/README.md")" "(../docs/DEPLOY.md#srv-vps-ops)" \
    "ops/README links the DEPLOY section"
assert_contains "$(cat "${RUNBOOK}")" "\`/srv/vps-ops\` and \`doctor.sh\` are" \
    "the runbook states the shared gate's posture"
assert_contains "$(cat "${RUNBOOK}")" "\`root:root 755\`" \
    "the runbook names the shared gate's owner and mode"

# --- the RumaQ retirements stay pinned and out of the live inventory ----
RUMAQ_MANIFEST="${ROOT}/rumaq/manifest"
for pin in \
    'retire|/etc/sudoers.d/rumaq-scraper-deploy|aaff61380c85bd2456c617d997a5697203695220c8cc503e5891d85d81ada196' \
    'retire|/usr/local/sbin/rumaq-scraper-ingest-url|db220c16b94eddb6ec1f7e5cecbec4acf4d9987f7c7b677e48d8419ddaca06f4' \
    'retire|/etc/rumaq-scraper/render.env|4cfcf661ae0acc9d075c5b77464cd7031b40110a870b44d0050b2911ef225561'; do
    assert_contains "$(cat "${RUMAQ_MANIFEST}")" "${pin}" "rumaq/manifest keeps the pin ${pin%%|*}"
done
# The v2 safety pause (RumaQ #761) is the property the legacy units must keep,
# and the activation (vps #56) is the reviewed change that lifted it for the
# v2 app units: their rows are enable_now and the env files are gated. Whole
# lines, so a commented-out copy cannot satisfy the pin.
for row in \
    'disable_now|rumaq-scraper-agent.service' \
    'disable_now|rumaq-scraper.timer' \
    'artifact|config|systemd/rumaq-web-api.service|/etc/systemd/system/rumaq-web-api.service|root|root|644|systemd' \
    'artifact|config|systemd/rumaq-worker.service|/etc/systemd/system/rumaq-worker.service|root|root|644|systemd' \
    'artifact|config|systemd/rumaq-migrate.service|/etc/systemd/system/rumaq-migrate.service|root|root|644|systemd' \
    'enable_now|rumaq-web-api.service' \
    'enable_now|rumaq-worker.service' \
    'env|/etc/rumaq-app/web-api.env' \
    'env|/etc/rumaq-app/worker.env' \
    'env|/etc/rumaq-app/migrate.env' \
    'env_example|env/web-api.env.example' \
    'env_example|env/worker.env.example' \
    'env_example|env/migrate.env.example' \
    'requires|RUMAQ_DATABASE_URL RUMAQ_MIGRATOR_DATABASE_URL' \
    'dir|/srv/rumaq-app|rumaq-app|rumaq-app|755'; do
    if grep -qxF -- "${row}" "${RUMAQ_MANIFEST}"; then
        ok
    else
        bad "rumaq/manifest lost a row: [${row}]"
    fi
done
# Only the two app units carry a service row, and it is enable_now: the
# migrate unit is never enabled, and runs only as their dependency.
assert_eq "$(grep -cE '^(enable|enable_now|disable_now|reset_failed)\|rumaq-(web-api|worker|migrate)\.service$' "${RUMAQ_MANIFEST}")" "2" \
    "only the two v2 app units carry a service row"
assert_no_file "${ROOT}/rumaq/env/render.env.example"
assert_no_file "${ROOT}/rumaq/bin/rumaq-scraper-ingest-url"
# shellcheck disable=SC2016  # literal markdown table cells
assert_not_contains "$(cat "${RESOURCES}")" '| `/etc/rumaq-scraper/render.env` |' \
    "RESOURCES lists no retired render.env"
# shellcheck disable=SC2016
assert_not_contains "$(cat "${RESOURCES}")" '| `rumaq-scraper-ingest-url` |' \
    "RESOURCES lists no retired helper"
assert_contains "$(cat "${ROOT}/rumaq/README.md")" "retire|" "rumaq's README names the retire rows"
# --- RumaQ v2's database: one reviewed file, run by the runbook, gated in CI ---
# vps #53: the applier has no SQL verb, so the database is the one host change
# made by hand. The runbook must run the file exactly as the CI gate does.
assert_file_exists "${ROOT}/rumaq/postgres/bootstrap.sql" "the RumaQ v2 bootstrap file exists"
assert_contains "$(cat "${ROOT}/rumaq/postgres/bootstrap.sql")" '\set ON_ERROR_STOP on' \
    "the bootstrap file stops at its first error even without -v"
assert_contains "$(cat "${RUNBOOK}")" 'sudo -u postgres psql -X -v ON_ERROR_STOP=1' \
    "the runbook runs the bootstrap with the CI gate's own psql flags"
assert_contains "$(cat "${RUNBOOK}")" "psql -X -c '\\password rumaq_migrator'" \
    "the runbook sets passwords at psql's hidden prompt"
assert_contains "$(cat "${ROOT}/.github/workflows/ci.yml")" 'bash tests/rumaq-db-container.sh' \
    "CI runs the bootstrap gate"
assert_contains "$(cat "${APPLIER}")" 'tests/rumaq-db-container.sh' \
    "APPLIER lists the bootstrap gate"
assert_contains "$(cat "${RESOURCES}")" 'rumaq/postgres/bootstrap.sql' \
    "RESOURCES names the bootstrap file as the config path of the database"
assert_not_contains "$(cat "${RESOURCES}")" 'RumaQ has no database' \
    "RESOURCES records RumaQ's database"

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
assert_contains "$(cat "${RUNBOOK}")" "grep -cF 'EnvironmentFile=/etc/rumaq/scraper.env'" \
    "the runbook counts the new EnvironmentFile lines"
assert_contains "$(cat "${RUNBOOK}")" '-eq 3' \
    "the runbook fails unless exactly three units carry the new path"
assert_contains "$(cat "${RUNBOOK}")" "grep -Fq '/etc/rumaq-scraper/'" \
    "the runbook fails if a unit still names the old path"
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

# --- every app README carries its identity, env and TLS rule ------------
for app in homepage gunbatte rumaq kajianq; do
    readme="${ROOT}/${app}/README.md"
    case "${app}" in
        homepage)
            repo='https://github.com/ahaqqu/homepage'; wf='deploy.yml'
            cmd='vps-deploy homepage'; envp='/etc/homepage/proxy.env'; tls='certbot owns its TLS half' ;;
        gunbatte)
            repo='https://github.com/ahaqqu/gunbatte'; wf='deploy.yml'
            cmd='vps-deploy gunbatte'; envp='/etc/gunbatte/proxy.env'; tls='certbot owns its TLS half' ;;
        rumaq)
            repo='https://github.com/ahaqqu/RumaQ'; wf='deploy.yml'
            cmd='vps-deploy rumaq'; envp='/etc/rumaq/scraper.env'; tls='no inbound' ;;
        kajianq)
            repo='https://github.com/ahaqqu/KajianQ'; wf='deploy-vps.yml'
            cmd='kajianq-deploy'; envp='/etc/kajianq/'; tls='cert-only' ;;
    esac
    assert_contains "$(cat "${readme}")" "${repo}" "${app}'s README links its repository"
    assert_contains "$(cat "${readme}")" ".github/workflows/${wf}" "${app}'s README links its workflow"
    assert_contains "$(cat "${readme}")" "manifest" "${app}'s README names its manifest"
    assert_contains "$(cat "${readme}")" "../docs/APPLIER.md" "${app}'s README links APPLIER"
    assert_contains "$(cat "${readme}")" "${cmd}" "${app}'s README carries its deploy identity/command"
    assert_contains "$(cat "${readme}")" "${envp}" "${app}'s README carries its env path"
    assert_contains "$(cat "${readme}")" "${tls}" "${app}'s README carries its TLS rule"
done

# --- app-specific facts restored after review ---------------------------
assert_contains "$(cat "${ROOT}/gunbatte/README.md")" \
    "sudo /usr/local/sbin/gunbatte-nginx-reconcile --dry-run" "gunbatte's README keeps the dry-run command"
assert_contains "$(cat "${ROOT}/gunbatte/README.md")" \
    "sudo /usr/local/sbin/gunbatte-nginx-reconcile" "gunbatte's README keeps the apply command"
assert_contains "$(cat "${ROOT}/gunbatte/README.md")" "add-only" "gunbatte's README keeps the add-only scope"
assert_contains "$(cat "${ROOT}/gunbatte/README.md")" "never hostnames" "gunbatte's README keeps the helper's limits"
assert_contains "$(cat "${ROOT}/kajianq/README.md")" "sudo -n /usr/local/sbin/vps-deploy kajianq" \
    "kajianq's README carries the helper command"
assert_contains "$(cat "${ROOT}/kajianq/README.md")" "/srv/vps-incoming/kajianq.tar.gz" \
    "kajianq's README names the artifact path"
assert_not_contains "$(cat "${ROOT}/kajianq/README.md")" "byte-identical" \
    "kajianq's README has no byte-identity constraint"
assert_contains "$(cat "${RESOURCES}")" "/var/lib/kajianq/backup-provenance" \
    "RESOURCES names the real backup marker"
assert_not_contains "$(cat "${RESOURCES}")" "backup-pending" \
    "RESOURCES has no stale backup marker"
assert_contains "$(cat "${RESOURCES}")" "pdftoppm" \
    "RESOURCES records the indomaret pdftoppm dependency"
assert_contains "$(cat "${ROOT}/rumaq/README.md")" "pdftoppm" \
    "rumaq's README carries its pdftoppm runtime dependency"
assert_contains "$(cat "${ROOT}/runbook/BOOTSTRAP.md")" "poppler-utils" \
    "the runbook lists poppler-utils among the prerequisites"

finish
