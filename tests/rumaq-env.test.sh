#!/usr/bin/env bash
# tests/rumaq-env.test.sh
#
# Invariant under test: RumaQ has one root-only service environment, read from
# the same path by every unit, and the retired helper/render.env have no active
# path left. The manifest declares the single file, the `/etc/rumaq` directory,
# the three hash-pinned retirements and no helper artifact. The path guards are
# mutation-checked: a copy that points a unit or the manifest back at the
# retired directory must fail the guard.
# RumaQ v2's units each read their own file under /etc/rumaq-app (vps #54);
# v2_unit_env_guard covers them and is mutation-checked the same way.

# shellcheck disable=SC2119  # bare run_apply uses the default install mode
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

RUMAQ="${REPO_UNDER_TEST}/rumaq"
MANIFEST="${RUMAQ}/manifest"
OLD_DIR=/etc/rumaq-scraper
NEW_ENV=/etc/rumaq/scraper.env

# unit_env_guard <systemd-dir> — every scraper service in the directory reads
# the single env file and none names the retired directory. The v2 units read
# their own files: v2_unit_env_guard covers them, and the deploy contract's
# self-check unit has no EnvironmentFile at all (it is the health gate, not a
# reader), so it is skipped with them.
unit_env_guard() {
    local dir="$1" unit
    for unit in "${dir}"/*.service; do
        [ -f "${unit}" ] || continue
        case "$(basename "${unit}")" in
            rumaq-web-api.service | rumaq-worker.service | rumaq-migrate.service | rumaq-app-selfcheck.service | rumaq-backup.service) continue ;;
        esac
        grep -qxF "EnvironmentFile=${NEW_ENV}" "${unit}" || return 1
        if grep -qF "${OLD_DIR}" "${unit}"; then
            return 1
        fi
    done
    return 0
}

# v2_unit_env_guard <systemd-dir> — each v2 unit reads exactly one file, its
# own under /etc/rumaq-app, and names neither the scraper's file nor the
# retired directory (vps #54). The guard is a plain predicate: every failure
# returns 1, so the caller names the unit class, and the 5b mutation below
# proves it rejects a unit pointed at the scraper's file.
v2_unit_env_guard() {
    local dir="$1" unit
    for unit in rumaq-web-api rumaq-worker rumaq-migrate; do
        [ -f "${dir}/${unit}.service" ] || return 1
        # The file carries the entrypoint's name: web-api.env, worker.env, migrate.env.
        grep -qxF "EnvironmentFile=/etc/rumaq-app/${unit#rumaq-}.env" "${dir}/${unit}.service" || return 1
        [ "$(grep -c '^EnvironmentFile=' "${dir}/${unit}.service")" = "1" ] || return 1
        if grep -qF "${NEW_ENV}" "${dir}/${unit}.service" || grep -qF "${OLD_DIR}" "${dir}/${unit}.service"; then
            return 1
        fi
    done
    return 0
}

# manifest_env_guard <manifest> — the active env and directory rows are the
# single path (the activation's three v2 env rows gate /etc/rumaq-app, vps
# #56), and no artifact installs the retired helper.
manifest_env_guard() {
    local manifest="$1"
    [ "$(grep -c '^env|/etc/rumaq/' "${manifest}")" = "1" ] || return 1
    grep -qxF "env|${NEW_ENV}" "${manifest}" || return 1
    grep -qxF 'env_example|env/scraper.env.example' "${manifest}" || return 1
    grep -qxF 'requires|RUMAQ_INGEST_URL' "${manifest}" || return 1
    grep -qxF 'dir|/etc/rumaq|root|root|750' "${manifest}" || return 1
    [ "$(grep -c '^env|/etc/rumaq-app/' "${manifest}")" = "4" ] || return 1
    [ "$(grep -c '^env_example|env/' "${manifest}")" = "5" ] || return 1
    grep -qxF 'requires|RUMAQ_DATABASE_URL RUMAQ_MIGRATOR_DATABASE_URL' "${manifest}" || return 1
    # The v2 site's render env (vps #55, V3): its own operator-owned file and
    # requires row, never merged into the entrypoints' parsed env.
    grep -qxF 'env|/etc/rumaq-app/site.env' "${manifest}" || return 1
    grep -qxF 'requires|RUMAQ_DOMAIN RUMAQ_TLS_CERT RUMAQ_TLS_KEY' "${manifest}" ||
        return 1
    if grep -qE "^env\\|${OLD_DIR}|^dir\\|${OLD_DIR}" "${manifest}"; then
        return 1
    fi
    if grep -q '^artifact|.*rumaq-scraper-ingest-url' "${manifest}"; then
        return 1
    fi
    return 0
}

# --- 1. the committed units and manifest pass their guards -----------------
assert_file_exists "${RUMAQ}/systemd/rumaq-scraper.service"
assert_file_exists "${RUMAQ}/systemd/rumaq-scraper-agent.service"
assert_file_exists "${RUMAQ}/systemd/rumaq-scraper-selfcheck.service"
assert_file_exists "${RUMAQ}/systemd/rumaq-scraper.timer"
unit_env_guard "${RUMAQ}/systemd" || bad "a rumaq scraper unit does not read the single env file"
v2_unit_env_guard "${RUMAQ}/systemd" || bad "a rumaq v2 unit does not read its own env file"
manifest_env_guard "${MANIFEST}" || bad "the rumaq manifest does not declare the single env file"

# The timer has no EnvironmentFile; it starts the nightly unit.
assert_not_contains "$(cat "${RUMAQ}/systemd/rumaq-scraper.timer")" "EnvironmentFile=" \
    "the timer itself reads no env file"

# --- 2. the retired helper/render.env are declared, not installed ----------
assert_no_file "${RUMAQ}/bin/rumaq-scraper-ingest-url" "the helper source is deleted"
assert_no_file "${RUMAQ}/env/render.env.example" "the separate render.env template is deleted"
assert_file_exists "${RUMAQ}/env/scraper.env.example" "the single template exists"
assert_contains "$(cat "${MANIFEST}")" \
    'retire|/usr/local/sbin/rumaq-scraper-ingest-url|db220c16b94eddb6ec1f7e5cecbec4acf4d9987f7c7b677e48d8419ddaca06f4' \
    "the helper retirement pins its installed bytes"
assert_contains "$(cat "${MANIFEST}")" \
    'retire|/etc/rumaq-scraper/render.env|4cfcf661ae0acc9d075c5b77464cd7031b40110a870b44d0050b2911ef225561' \
    "the render.env retirement pins the runbook-produced bytes"
assert_contains "$(cat "${MANIFEST}")" \
    'retire|/etc/sudoers.d/rumaq-scraper-deploy|aaff61380c85bd2456c617d997a5697203695220c8cc503e5891d85d81ada196' \
    "the legacy sudoers grant keeps its pinned retirement"

# --- 3. no grant exposes the retired helper --------------------------------
for file in "${RUMAQ}/sudoers/rumaq-deploy" \
    "${REPO_UNDER_TEST}/kajianq/sudoers/kajianq-deploy"; do
    assert_file_exists "${file}"
    active="$(grep -v '^[[:space:]]*#' "${file}")"
    assert_not_contains "${active}" "rumaq-scraper-ingest-url" \
        "$(basename "${file}") grants no retired helper"
    assert_not_contains "${active}" "rumaq-scraper-deploy" \
        "$(basename "${file}") grants no retired fragment command"
done

# --- 4. a fixture apply installs no helper and keeps the env untouched ------
new_sandbox
make_stubs
make_root
make_env
make_repo
env_before="$(sha256sum "${ROOT}${NEW_ENV}" | cut -d' ' -f1)"
run_apply
assert_status 0 "the consolidated rumaq set applies"
assert_eq "$(stat -c '%a' "${ROOT}/etc/rumaq")" "750" "the single config directory is root-only 0750"
assert_file_exists "${ROOT}${NEW_ENV}" "the live env file is untouched"
assert_eq "$(sha256sum "${ROOT}${NEW_ENV}" | cut -d' ' -f1)" "${env_before}" \
    "the applier never rewrites the operator env file"
assert_no_file "${ROOT}/usr/local/sbin/rumaq-scraper-ingest-url" "no helper is installed"
assert_no_file "${ROOT}${OLD_DIR}" "the retired directory is not created"
for unit in rumaq-scraper.service rumaq-scraper-agent.service rumaq-scraper-selfcheck.service; do
    assert_contains "$(cat "${ROOT}/etc/systemd/system/${unit}")" "EnvironmentFile=${NEW_ENV}" \
        "${unit} reads the single env file"
done

# --- 5. mutation check: the unit path guard rejects the old path ------------
mutated="${SANDBOX}/mutated-systemd"
cp -a "${RUMAQ}/systemd" "${mutated}"
sed -i "s#EnvironmentFile=${NEW_ENV}#EnvironmentFile=${OLD_DIR}/env#" "${mutated}/rumaq-scraper.service"
if unit_env_guard "${mutated}"; then
    bad "the unit path guard accepted a unit that names the retired directory"
else
    ok
fi

# --- 5b. mutation check: the v2 unit guard rejects the scraper's file --------
mutated="${SANDBOX}/mutated-systemd-v2"
cp -a "${RUMAQ}/systemd" "${mutated}"
sed -i "s#EnvironmentFile=/etc/rumaq-app/web-api.env#EnvironmentFile=${NEW_ENV}#" "${mutated}/rumaq-web-api.service"
if v2_unit_env_guard "${mutated}"; then
    bad "the v2 unit guard accepted a unit that reads the scraper's env file"
else
    ok
fi

# --- 6. mutation check: the manifest path guard rejects the old env row -----
mutated_manifest="${SANDBOX}/manifest.mutated"
sed "s#^env|${NEW_ENV}#env|${OLD_DIR}/env#" "${MANIFEST}" >"${mutated_manifest}"
if manifest_env_guard "${mutated_manifest}"; then
    bad "the manifest path guard accepted the retired env path"
else
    ok
fi

# --- 7. P4-6 templates and scraper deploy pause contract --------------------
WEB_API_EXAMPLE="${RUMAQ}/env/web-api.env.example"
SCRAPER_EXAMPLE="${RUMAQ}/env/scraper.env.example"
SCRAPER_CONF="${RUMAQ}/deploy.conf"

assert_file_exists "${WEB_API_EXAMPLE}" "the web-api env example exists"
web_api_text="$(cat "${WEB_API_EXAMPLE}")"
for key in \
    'RUMAQ_DATABASE_URL=postgres://rumaq_app:CHANGE_ME@127.0.0.1:5432/rumaq' \
    'RUMAQ_PORT=8095' \
    'RUMAQ_LOG_LEVEL=info'; do
    assert_contains "${web_api_text}" "${key}" "web-api.env.example keeps ${key%%=*} active"
done
for key in \
    RUMAQ_OIDC_ISSUER \
    RUMAQ_OIDC_CLIENT_ID \
    RUMAQ_OIDC_REDIRECT_URI \
    RUMAQ_PUBLIC_ORIGIN \
    RUMAQ_PUBLIC_EVIDENCE_BASE_URL \
    RUMAQ_INGEST_TOKEN_HASH \
    RUMAQ_R2_ENDPOINT \
    RUMAQ_R2_PUBLIC_BUCKET \
    RUMAQ_R2_PRIVATE_BUCKET \
    RUMAQ_R2_ACCESS_KEY_ID \
    RUMAQ_R2_SECRET_ACCESS_KEY; do
    if grep -qE "^#[[:space:]]*${key}=" "${WEB_API_EXAMPLE}"; then
        ok
    else
        bad "web-api.env.example is missing commented placeholder for ${key}"
    fi
done
assert_eq "$(grep -cE '^[[:space:]]*(#[[:space:]]*)?RUMAQ_RETENTION_[A-Za-z0-9_]*=' "${WEB_API_EXAMPLE}" || true)" \
    "0" "web-api.env.example declares no RUMAQ_RETENTION_* key"

scraper_text="$(cat "${SCRAPER_EXAMPLE}")"
assert_contains "${scraper_text}" "RUMAQ_INGEST_URL=CHANGE_ME" \
    "scraper.env.example keeps RUMAQ_INGEST_URL=CHANGE_ME"
for key in RUMAQ_V2_INGEST_URL RUMAQ_V2_INGEST_TOKEN; do
    if grep -qE "^#[[:space:]]*${key}=" "${SCRAPER_EXAMPLE}"; then
        ok
    else
        bad "scraper.env.example is missing commented placeholder for ${key}"
    fi
done

parsed_rumaq_conf="$(
    bash -c '
        die() { printf "%s\n" "$*" >&2; exit 9; }
        # shellcheck source=/dev/null
        source "'"${REPO_UNDER_TEST}"'/vps/lib/vps-deploy-config.sh"
        deploy_config_parse "$1" "$1" rumaq 0 0
        printf "kind=%s\nunits=%s\npreserve=%s\nhealth_unit=%s\n" \
            "${DEPLOY_CFG[kind]-}" "${DEPLOY_CFG[units]-}" \
            "${DEPLOY_CFG[preserve]-}" "${DEPLOY_CFG[health_unit]-}"
    ' parse-rumaq-conf "${SCRAPER_CONF}" 2>&1
)" || bad "rumaq/deploy.conf failed deploy_config_parse: ${parsed_rumaq_conf}"
assert_contains "${parsed_rumaq_conf}" "kind=static" "rumaq/deploy.conf parses with kind=static"
assert_contains "${parsed_rumaq_conf}" "units=" "rumaq/deploy.conf parses with empty units="
assert_contains "${parsed_rumaq_conf}" "preserve=browsers" "rumaq/deploy.conf preserves browsers"
assert_contains "${parsed_rumaq_conf}" "health_unit=rumaq-scraper-selfcheck.service" \
    "rumaq/deploy.conf keeps the scraper self-check health_unit"
assert_eq "$(grep -cE '^[^#].*rumaq-scraper-agent\.service' "${SCRAPER_CONF}" || true)" "0" \
    "rumaq/deploy.conf does not list rumaq-scraper-agent.service in any active setting"

# --- 8. P5-8 secret isolation, R2 custom domain & rumaq-v2 nginx surface ----
assert_eq "$(grep -cE '^GEMINI_API_KEY=$' "${SCRAPER_EXAMPLE}" || true)" "1" \
    "scraper.env.example declares an empty GEMINI_API_KEY= placeholder"
for non_scraper_env in \
    "${RUMAQ}/env/web-api.env.example" \
    "${RUMAQ}/env/worker.env.example" \
    "${RUMAQ}/env/migrate.env.example"; do
    assert_eq "$(grep -c 'GEMINI_API_KEY' "${non_scraper_env}" || true)" "0" \
        "$(basename "${non_scraper_env}") never references GEMINI_API_KEY"
done
assert_eq "$(grep -cE '^#[[:space:]]*RUMAQ_PUBLIC_EVIDENCE_BASE_URL=https://media\.rumaq\.ahaqqu\.com$' "${WEB_API_EXAMPLE}" || true)" \
    "1" "web-api.env.example documents the production R2 custom domain https://media.rumaq.ahaqqu.com"
assert_eq "$(grep -cE '^#[[:space:]]*RUMAQ_OIDC_CLIENT_ID=rumaq$' "${WEB_API_EXAMPLE}" || true)" \
    "1" "web-api.env.example documents RUMAQ_OIDC_CLIENT_ID=rumaq"
assert_eq "$(grep -cE '^#[[:space:]]*RUMAQ_OIDC_REDIRECT_URI=https://rumaq\.ahaqqu\.com/account/callback$' "${WEB_API_EXAMPLE}" || true)" \
    "1" "web-api.env.example documents RUMAQ_OIDC_REDIRECT_URI for rumaq.ahaqqu.com"
assert_eq "$(grep -cE '^#[[:space:]]*RUMAQ_PUBLIC_ORIGIN=https://rumaq\.ahaqqu\.com$' "${WEB_API_EXAMPLE}" || true)" \
    "1" "web-api.env.example documents RUMAQ_PUBLIC_ORIGIN for rumaq.ahaqqu.com"
SITE_EXAMPLE="${RUMAQ}/env/site.env.example"
site_example_text="$(cat "${SITE_EXAMPLE}")"
for key in RUMAQ_DOMAIN RUMAQ_TLS_CERT RUMAQ_TLS_KEY; do
    assert_contains "${site_example_text}" "${key}=" "site.env.example declares ${key}"
done
assert_not_contains "${site_example_text}" "RUMAQ_V2_" "site.env.example retires RUMAQ_V2_* keys"
assert_eq "$(grep -c '^disable_now|rumaq-scraper-agent\.service$' "${MANIFEST}" || true)" "1" \
    "rumaq/manifest keeps rumaq-scraper-agent.service disabled"
assert_eq "$(grep -c '^disable_now|rumaq-scraper\.timer$' "${MANIFEST}" || true)" "1" \
    "rumaq/manifest keeps rumaq-scraper.timer disabled"

RUMAQ_V2_CONF="${RUMAQ}/nginx/rumaq-v2.conf"
assert_file_exists "${RUMAQ_V2_CONF}" "rumaq-v2.conf exists"
rv2_text="$(cat "${RUMAQ_V2_CONF}")"
assert_not_contains "${rv2_text}" "\$proxy_add_x_forwarded_for" \
    "rumaq-v2.conf never uses \$proxy_add_x_forwarded_for"
assert_not_contains "${rv2_text}" "RUMAQ_V2_" \
    "rumaq-v2.conf uses __RUMAQ_* placeholders instead of __RUMAQ_V2_*"
assert_not_contains "${rv2_text}" "rumaq-v2.ahaqqu.com" \
    "rumaq-v2.conf retires rumaq-v2.ahaqqu.com"

nginx_loc_block() {
    local file="$1" loc="$2"
    awk -v target="location ${loc} {" '
        index($0, target) { in_block = 1 }
        in_block { print; depth += gsub(/\{/, "{") - gsub(/\}/, "}"); if (depth <= 0) exit }
    ' "${file}"
}

internal_block="$(nginx_loc_block "${RUMAQ_V2_CONF}" '/internal/')"
assert_contains "${internal_block}" "return 404;" "rumaq-v2.conf /internal/ returns 404"
assert_not_contains "${internal_block}" "proxy_pass" "rumaq-v2.conf /internal/ never proxies"
for hdr in "Strict-Transport-Security" "X-Content-Type-Options" "X-Frame-Options"; do
    assert_contains "${internal_block}" "${hdr}" "rumaq-v2.conf /internal/ keeps ${hdr}"
done

admin_block="$(nginx_loc_block "${RUMAQ_V2_CONF}" '/api/admin/')"
assert_contains "${admin_block}" "proxy_pass http://127.0.0.1:8095;" "rumaq-v2.conf /api/admin/ proxies to 127.0.0.1:8095"
assert_contains "${admin_block}" "client_max_body_size 6m;" "rumaq-v2.conf /api/admin/ sets client_max_body_size 6m"
assert_contains "${admin_block}" "proxy_read_timeout 60s;" "rumaq-v2.conf /api/admin/ sets proxy_read_timeout 60s"

api_v1_block="$(nginx_loc_block "${RUMAQ_V2_CONF}" '/api/v1/')"
assert_contains "${api_v1_block}" "proxy_pass http://127.0.0.1:8095;" "rumaq-v2.conf /api/v1/ proxies to 127.0.0.1:8095"

account_block="$(nginx_loc_block "${RUMAQ_V2_CONF}" '/account/')"
healthz_block="$(nginx_loc_block "${RUMAQ_V2_CONF}" '= /healthz')"
readyz_block="$(nginx_loc_block "${RUMAQ_V2_CONF}" '= /readyz')"

# Extract the 443 server block before testing `location /` so port 80's redirect
# block is not matched.
rv2_ssl_block="$(awk '/listen 443 ssl;/,/^}/' "${RUMAQ_V2_CONF}")"
assert_contains "${rv2_ssl_block}" "http2 on;" "rumaq-v2.conf enables http2 on;"
assert_contains "${rv2_ssl_block}" "server_name __RUMAQ_DOMAIN__;" "rumaq-v2.conf 443 serves __RUMAQ_DOMAIN__"
assert_contains "${rv2_ssl_block}" "real_ip_header CF-Connecting-IP;" "rumaq-v2.conf enables CF-Connecting-IP realip"
assert_contains "${rv2_ssl_block}" "real_ip_recursive on;" "rumaq-v2.conf enables real_ip_recursive on;"
assert_contains "${rv2_ssl_block}" "set_real_ip_from 173.245.48.0/20;" "rumaq-v2.conf sets Cloudflare IPv4 CIDRs"
assert_contains "${rv2_ssl_block}" "set_real_ip_from 2400:cb00::/32;" "rumaq-v2.conf sets Cloudflare IPv6 CIDRs"

# Server-level (outside /internal/) must NOT declare add_header so Hono's
# secureHeaders is the single source on proxied responses.
rv2_ssl_non_internal="$(printf '%s\n' "${rv2_ssl_block}" | awk '
    /location \/internal\/ \{/ { skip = 1 }
    skip { depth += gsub(/\{/, "{") - gsub(/\}/, "}"); if (depth <= 0) { skip = 0; next }; next }
    { print }
')"
assert_not_contains "${rv2_ssl_non_internal}" "add_header " \
    "rumaq-v2.conf sets no add_header outside /internal/ so Hono secureHeaders is not duplicated"

root_block="$(printf '%s\n' "${rv2_ssl_block}" | awk '
    index($0, "location / {") { in_block = 1 }
    in_block { print; depth += gsub(/\{/, "{") - gsub(/\}/, "}"); if (depth <= 0) exit }
')"
assert_contains "${root_block}" "proxy_pass http://127.0.0.1:8095;" "rumaq-v2.conf / proxies to 127.0.0.1:8095"

for loc_name in "= /healthz" "= /readyz" "/account/" "/api/admin/" "/api/v1/" "/"; do
    case "${loc_name}" in
        "= /healthz") blk="${healthz_block}" ;;
        "= /readyz") blk="${readyz_block}" ;;
        "/account/") blk="${account_block}" ;;
        "/api/admin/") blk="${admin_block}" ;;
        "/api/v1/") blk="${api_v1_block}" ;;
        "/") blk="${root_block}" ;;
    esac
    for hdr in \
        "proxy_set_header Host \$host;" \
        "proxy_set_header X-Real-IP \$remote_addr;" \
        "proxy_set_header X-Forwarded-For \$remote_addr;" \
        "proxy_set_header X-Forwarded-Proto https;" \
        "proxy_set_header X-Forwarded-Host \$host;"; do
        assert_contains "${blk}" "${hdr}" "rumaq-v2.conf ${loc_name} sets ${hdr}"
    done
done

finish
