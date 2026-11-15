#!/usr/bin/env bash
# autq/bootstrap.sh — reproducible bring-up for AutQ's operator-owned host
# inputs, for BOTH instances (production and staging). The owner runs it
# with sudo, on the box; it is safe to re-run (existing files are kept,
# never overwritten, so a re-run converges and a migration can rsync state
# + secrets in first).
#
# WHAT IT CREATES — and what it deliberately does NOT:
#   - the instance's unprivileged service user (`autq` for production,
#     `autq-staging` for staging — never shared, AutQ audit 2026-11-15) and
#     its state root (/var/lib/autq or /var/lib/autq-staging)
#   - /etc/autq(/-staging) (env) and its secrets/ (LoadCredential sources):
#     the RSA signing key (PKCS#8, same shape `autq keygen` writes), the
#     audit HMAC key, the admin token
#   - the instance's env file from its template (Google client id from
#     $AUTQ_GOOGLE_CLIENT_ID when set)
#   - the TLS certificate (certbot `certonly --webroot`; DNS must already
#     point at this box)
# It NEVER writes anything the root applier installs (unit, vhost, deploy
# contract, sudoers grant) — those ride merged PRs and are gated on the
# files this script creates. Secrets are generated on the box and never
# leave it. The Google client secret cannot be generated: paste it into
# SECRETS_DIR/google-client-secret by hand (0600, root-owned).
#
# Production and staging never share key material, database, admin token,
# Google client or service account (AutQ D8): run this script once per
# instance.
#
# Usage (root, on the box):
#   autq/bootstrap.sh prod pre-merge       # user, dirs, secrets, env, cert
#   autq/bootstrap.sh staging pre-merge    # the staging instance's inputs
#   autq/bootstrap.sh prod verify          # start if needed, then prove it
#   autq/bootstrap.sh staging verify
#   autq/bootstrap.sh prod register-app '<json>'   # POST /internal/admin/clients
#
# Order per instance: pre-merge → merge the vps PR (applier installs unit +
# vhost) → bin/bootstrap (the deploy identity) → ship the binary via the
# deploy contract → verify → register-app. autq/README.md carries the
# sequence; the staging gates live in AutQ's docs/STAGING.md.
#
# MIGRATION ORDER — dedicated staging service user (AutQ audit 2026-11-15,
# systemd:staging-and-prod-units-share-user-autq). The vps PR that flips
# autq-staging.service to User=autq-staging must land in this exact order:
#   1. sudo autq/bootstrap.sh staging pre-merge   # from a clean checkout of
#      that PR's branch, BEFORE the merge. It creates the autq-staging user:
#      the first post-merge applier pass converges dir|/var/lib/autq-staging
#      with a chown that FAILS the whole single-writer transaction until the
#      user exists. Everything already provisioned is kept, and an existing
#      state root keeps its current owner — the still-running unit must not
#      lose its state mid-bring-up.
#   2. Merge the vps PR. The applier installs the new unit, converges the
#      top-level dir row, and daemon-reloads (it never restarts).
#   3. sudo autq/bootstrap.sh staging verify      # completes the flip:
#      chown -R the state root (the applier owns only the top directory),
#      restart when the running uid differs from the declared User=, then
#      the usual /healthz proof. Before the merge this step is a no-op —
#      the installed unit still declares the old user.
# Production needs no migration: its user and state root already agree.

set -euo pipefail
umask 077

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SELF_DIR}/.." && pwd)"

INSTANCE="${1:-}"
ACTION="${2:-}"

log() { printf '[bootstrap] %s\n' "$*"; }
die() { printf '[bootstrap] FAIL: %s\n' "$*" >&2; exit 1; }

case "${INSTANCE}" in
    prod)
        DOMAIN="autq.ahaqqu.com"
        UNIT="autq.service"
        ENV_FILE="/etc/autq/autq.env"
        SECRETS_DIR="/etc/autq/secrets"
        SERVICE_USER="autq"
        STATE_ROOT="/var/lib/autq"
        BINARY="/srv/autq.app/autq"
        VHOST="/etc/nginx/sites-enabled/autq.conf"
        PORT="8090"
        TEMPLATE="${REPO_ROOT}/autq/env/autq.env.example"
        ;;
    staging)
        DOMAIN="autq-staging.ahaqqu.com"
        UNIT="autq-staging.service"
        ENV_FILE="/etc/autq-staging/autq-staging.env"
        SECRETS_DIR="/etc/autq-staging/secrets"
        SERVICE_USER="autq-staging"
        STATE_ROOT="/var/lib/autq-staging"
        BINARY="/srv/autq-staging.app/autq"
        VHOST="/etc/nginx/sites-enabled/autq-staging.conf"
        PORT="8091"
        TEMPLATE="${REPO_ROOT}/autq-staging/env/autq-staging.env.example"
        ;;
    *)
        die "first argument must be 'prod' or 'staging' (got '${INSTANCE}')"
        ;;
esac
HEALTHZ="http://127.0.0.1:${PORT}/healthz"
TLS_CERT="/etc/letsencrypt/live/${DOMAIN}/fullchain.pem"
TLS_KEY="/etc/letsencrypt/live/${DOMAIN}/privkey.pem"

need_root() { [ "$(id -u)" -eq 0 ] || die "run as root (sudo)"; }

# Refuse a dirty checkout so the bytes running are the bytes a human can
# read (same rule as bin/bootstrap).
clean_checkout() {
    if git -C "${REPO_ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        [ -z "$(git -C "${REPO_ROOT}" status --porcelain)" ] ||
            die "checkout ${REPO_ROOT} has uncommitted changes; run from a clean clone"
        log "running from ${REPO_ROOT} @ $(git -C "${REPO_ROOT}" describe --always)"
    else
        log "not a git checkout — verify the script's provenance yourself"
    fi
}

# gen_secret <path> — create a root-only 0600 secret if absent; never
# overwrite (a re-run and a migrated box must keep existing credentials).
gen_secret() {
    local path="$1"
    if [ -s "${path}" ]; then
        log "kept existing $(basename "${path}")"
        return
    fi
    local tmp="${path}.new.$$"
    openssl rand -hex 32 >"${tmp}"
    install -o root -g root -m 0600 "${tmp}" "${path}"
    rm -f "${tmp}"
    log "generated ${path}"
}

# gen_signing_key <path> — RSA-2048 PKCS#8, the exact format `autq keygen`
# writes; the app derives the RFC 7638 thumbprint kid at startup, so no
# binary is needed before the first deploy.
gen_signing_key() {
    local path="$1"
    if [ -s "${path}" ]; then
        log "kept existing $(basename "${path}")"
        return
    fi
    local tmp="${path}.new.$$"
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "${tmp}"
    install -o root -g root -m 0600 "${tmp}" "${path}"
    rm -f "${tmp}"
    log "generated ${path}"
}

check_env_no_template() {
    if grep -q '^AUTQ_[A-Z_]*=CHANGE_ME' "${ENV_FILE}"; then
        grep -n 'CHANGE_ME' "${ENV_FILE}" || true
        die "${ENV_FILE} still carries CHANGE_ME values; edit them (sudoedit ${ENV_FILE})"
    fi
}

ensure_user_and_dirs() {
    if ! id -u "${SERVICE_USER}" >/dev/null 2>&1; then
        useradd --system --home-dir "${STATE_ROOT}" --shell /usr/sbin/nologin "${SERVICE_USER}"
        log "created system user ${SERVICE_USER}"
    else
        log "kept existing user ${SERVICE_USER}"
    fi
    if [ -d "${STATE_ROOT}" ]; then
        # install -d would converge an EXISTING directory's owner/mode too,
        # cutting the still-running unit off its state mid-bring-up. Leave
        # it; `verify` converges it after the vps PR merged.
        log "kept existing state root ${STATE_ROOT} ($(stat -c '%U:%G' "${STATE_ROOT}"))"
    else
        install -d -o "${SERVICE_USER}" -g "${SERVICE_USER}" -m 700 "${STATE_ROOT}"
    fi
    install -d -o root -g root -m 750 "$(dirname "${ENV_FILE}")"
    install -d -o root -g root -m 700 "${SECRETS_DIR}"
    install -d -o root -g root -m 700 "${SECRETS_DIR}/keys"
    install -d -o root -g root -m 700 "${SECRETS_DIR}/retired"
    log "state root ${STATE_ROOT} (${SERVICE_USER} 0700), env dir (0750), secrets (0700)"
}

ensure_secrets() {
    gen_signing_key "${SECRETS_DIR}/keys/signing-current.pem"
    gen_secret "${SECRETS_DIR}/audit-hmac.key"
    gen_secret "${SECRETS_DIR}/admin-token"
    if [ -s "${SECRETS_DIR}/google-client-secret" ]; then
        log "kept existing google-client-secret"
    else
        log "STEP (manual): paste the Google OAuth client secret for ${DOMAIN}:"
        log "  sudo install -o root -g root -m 0600 /dev/stdin ${SECRETS_DIR}/google-client-secret"
        log "  (create the client in Google Cloud Console; its authorized redirect"
        log "   URI must list exactly https://${DOMAIN}/login/google/callback)"
        die "missing ${SECRETS_DIR}/google-client-secret — the unit cannot start without it"
    fi
}

ensure_env() {
    if [ -f "${ENV_FILE}" ]; then
        log "kept existing ${ENV_FILE}"
    else
        local tmp="${ENV_FILE}.new.$$"
        sed -e "s|^AUTQ_GOOGLE_CLIENT_ID=.*|AUTQ_GOOGLE_CLIENT_ID=${AUTQ_GOOGLE_CLIENT_ID:-CHANGE_ME}|" \
            "${TEMPLATE}" >"${tmp}"
        install -o root -g root -m 0600 "${tmp}" "${ENV_FILE}"
        rm -f "${tmp}"
        log "generated ${ENV_FILE} (override the client id with AUTQ_GOOGLE_CLIENT_ID)"
    fi
    check_env_no_template
}

dns_points_here() {
    local resolved
    resolved="$(getent ahostsv4 "${DOMAIN}" | awk '{print $1; exit}')"
    [ -n "${resolved}" ] || return 1
    hostname -I | tr ' ' '\n' | grep -Fx "${resolved}" >/dev/null
}

ensure_cert() {
    if [ -r "${TLS_CERT}" ] && [ -r "${TLS_KEY}" ]; then
        log "kept existing certificate for ${DOMAIN}"
        return
    fi
    if ! dns_points_here; then
        local name="${DOMAIN%.ahaqqu.com}"
        log "STEP (manual): in Cloudflare DNS, add an A record"
        log "  name '${name}' -> this box's IPv4, DNS-only (grey cloud)"
        log "then re-run: $0 ${INSTANCE} pre-merge"
        die "${DOMAIN} does not resolve to this box yet (certbot would fail)"
    fi
    if certbot certificates 2>/dev/null | grep -q "Domains: ${DOMAIN}"; then
        log "certbot already tracks ${DOMAIN}; waiting for ${TLS_CERT}"
        [ -r "${TLS_CERT}" ] || die "certbot knows ${DOMAIN} but ${TLS_CERT} is missing"
        return
    fi
    # The ACME path is served from /var/www/html by the packaged default
    # site before this instance's vhost exists (review-verified: unmatched
    # Hosts fall back to the default server).
    if nginx -T 2>/dev/null | grep -q 'acme-challenge'; then
        certbot certonly --webroot -w /var/www/html -d "${DOMAIN}" \
            --non-interactive --agree-tos --keep-until-expiring \
            || die "certbot webroot issuance failed; run it interactively: sudo certbot certonly --webroot -w /var/www/html -d ${DOMAIN}"
    else
        die "no ACME webroot handler found (packaged default site missing); issue the cert by hand"
    fi
    log "certificate issued at ${TLS_CERT}"
}

cmd_pre_merge() {
    need_root
    clean_checkout
    ensure_user_and_dirs
    ensure_secrets
    ensure_env
    ensure_cert
    log "${INSTANCE} pre-merge complete. Next:"
    log "  1. merge the vps PR (the applier installs unit + vhost within ~15 min)"
    log "  2. sudo /var/lib/vps/repo/bin/bootstrap   # creates the deploy identity"
    log "  3. ship the binary via the deploy contract (autq/README.md)"
    log "  4. $0 ${INSTANCE} verify"
}

cmd_verify() {
    need_root
    local failed=0
    check() {
        local desc="$1"; shift
        if "$@" >/dev/null 2>&1; then
            log "ok: ${desc}"
        else
            printf '[bootstrap] FAIL: %s\n' "${desc}" >&2
            failed=1
        fi
    }

    # The anchored form: the template's own comment mentions CHANGE_ME, so a
    # bare grep false-fails on a correctly provisioned file.
    if [ -f "${ENV_FILE}" ] && ! grep -q '^AUTQ_[A-Z_]*=CHANGE_ME' "${ENV_FILE}"; then
        log "ok: env file present and edited"
    else
        printf '[bootstrap] FAIL: %s missing or still carries CHANGE_ME\n' "${ENV_FILE}" >&2; failed=1
    fi
    local secret
    for secret in keys/signing-current.pem audit-hmac.key admin-token google-client-secret; do
        [ -s "${SECRETS_DIR}/${secret}" ] ||
            { printf '[bootstrap] FAIL: missing %s/%s (run: %s %s pre-merge)\n' "${SECRETS_DIR}" "${secret}" "$0" "${INSTANCE}" >&2; failed=1; }
    done
    check "binary deployed (${BINARY} — ship via the deploy contract)" test -x "${BINARY}"
    check "unit installed by the applier" test -f "/etc/systemd/system/${UNIT}"
    check "unit enabled (applier's enable row)" systemctl is-enabled "${UNIT}"
    check "vhost enabled" test -e "${VHOST}"
    [ "${failed}" -eq 0 ] || die "prerequisites missing — fix the FAIL lines above, then re-run $0 ${INSTANCE} verify"

    # --- uid convergence (AutQ audit 2026-11-15) --------------------------
    # The applier chowns only the TOP of the state root and daemon-reloads
    # without restarting, so a User= flip is completed HERE: converge the
    # tree recursively and restart a process whose running uid differs from
    # the unit's declared User=. A no-op in every other order: before the
    # vps PR merges the installed unit still declares the old user (nothing
    # is touched), and after the migration declared and running agree.
    local declared="" running="" pid=""
    declared="$(systemctl show -p User --value "${UNIT}" 2>/dev/null || true)"
    if systemctl is-active --quiet "${UNIT}"; then
        pid="$(systemctl show -p MainPID --value "${UNIT}" 2>/dev/null || true)"
        if [ -n "${pid}" ] && [ "${pid}" != "0" ]; then
            running="$(ps -o user= -p "${pid}" 2>/dev/null | tr -d '[:space:]' || true)"
        fi
    fi
    if [ "${declared}" != "${SERVICE_USER}" ]; then
        log "note: installed ${UNIT} declares User=${declared:-unset}; merge the vps PR first — state root left untouched"
    elif [ "${running}" != "${SERVICE_USER}" ]; then
        if [ -d "${STATE_ROOT}" ]; then
            chown -R "${SERVICE_USER}":"${SERVICE_USER}" "${STATE_ROOT}"
            log "converged ${STATE_ROOT} recursively to ${SERVICE_USER}:${SERVICE_USER}"
        fi
        if [ -n "${running}" ]; then
            log "${UNIT} runs as '${running}', the unit declares ${SERVICE_USER} — restarting under the declared user"
            systemctl restart "${UNIT}"
        fi
    fi

    if ! systemctl is-active --quiet "${UNIT}"; then
        log "service not active — starting it"
        systemctl start "${UNIT}"
    fi
    # Type=simple reports active immediately, so probe the HEALTH ENDPOINT
    # with retries instead of systemd state.
    local up=0
    for _ in $(seq 1 30); do
        if curl -fsS "${HEALTHZ}" >/dev/null 2>&1; then up=1; break; fi
        sleep 0.5
    done
    [ "${up}" -eq 1 ] ||
        die "loopback health never answered ${HEALTHZ} after 15s (journalctl -u ${UNIT} -n 50)"
    log "ok: service active, ${HEALTHZ} answers"
    if [ -x /srv/vps-ops/doctor.sh ]; then
        /srv/vps-ops/doctor.sh | grep -i autq || log "note: doctor.sh printed nothing autq-specific yet"
    fi
    if curl -fsS "https://${DOMAIN}/healthz" >/dev/null 2>&1; then
        log "ok: public probe https://${DOMAIN}/healthz"
    else
        log "note: public probe failed — acceptable if DNS is still propagating"
    fi
    log "${INSTANCE} verify complete. Register relying parties: $0 ${INSTANCE} register-app"
}

cmd_register_app() {
    need_root
    local body="${1:-{\}}"
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "${body}" | jq -e . >/dev/null || die "body is not valid JSON: ${body}"
    elif command -v python3 >/dev/null 2>&1; then
        printf '%s' "${body}" | python3 -m json.tool >/dev/null || die "body is not valid JSON: ${body}"
    fi
    [ -s "${SECRETS_DIR}/admin-token" ] || die "admin token missing — run $0 ${INSTANCE} pre-merge first"
    local status
    status="$(curl -sS -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer $(cat "${SECRETS_DIR}/admin-token")" \
        -H 'content-type: application/json' \
        -d "${body}" \
        "http://127.0.0.1:${PORT}/internal/admin/clients")" ||
        die "admin API unreachable on ${HEALTHZ} — is the service up?"
    [ "${status}" = "200" ] || [ "${status}" = "201" ] ||
        die "admin API answered HTTP ${status} (body suppressed — check the service audit log)"
    log "registered relying party on ${INSTANCE} (HTTP ${status}); the client row is audited"
}

case "${ACTION}" in
    pre-merge) cmd_pre_merge ;;
    verify) cmd_verify ;;
    register-app) shift 2 || true; cmd_register_app "${1:-}" ;;
    *) die "second argument must be 'pre-merge', 'verify' or 'register-app' (got '${ACTION}')" ;;
esac
