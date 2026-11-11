#!/usr/bin/env bash
# dokumenq/bootstrap.sh — reproducible bring-up for DokumenQ's operator-owned
# host inputs. The owner runs it with sudo, on the box; it is the scriptable
# form of the DQ pre-merge steps in RumaQ's docs/MANUAL_ACTIONS.md and is safe
# to re-run on this box or a fresh one (migration).
#
# WHAT IT CREATES — and what it deliberately does NOT:
#   - the unprivileged `dokumenq` service user and its state root /srv/dokumenq
#   - /etc/dokumenq (env) and /etc/dokumenq/secrets (LoadCredential sources)
#   - the operator env file /etc/dokumenq/dokumenq.env from the template
#   - the TLS certificate (certbot `certonly --webroot`, with verified
#     fallbacks; DNS must already point at this box)
# It NEVER writes anything the root applier installs (unit, vhost, deploy
# contract, sudoers grant) — those ride merged PRs and are gated on the files
# this script creates. Secrets are generated on the box and never leave it;
# existing files are kept, never overwritten, so a re-run converges and a
# migration can rsync state + secrets in first (dokumenq/README.md).
#
# Usage (root, on the box):
#   dokumenq/bootstrap.sh pre-merge              # user, dirs, secrets, env, cert
#   dokumenq/bootstrap.sh verify                 # start if needed, then prove it
#   dokumenq/bootstrap.sh register-app [JSON]    # register a consumer app (§5.3)
#
# Order on a fresh box: pre-merge → merge the vps PR → bin/bootstrap (the
# dokumenq-deploy identity) → ship the binary via the deploy contract →
# verify → register-app. dokumenq/README.md carries the whole sequence.

set -euo pipefail
umask 077

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SELF_DIR}/.." && pwd)"

DOMAIN="dokumenq.ahaqqu.com"
ENV_FILE="/etc/dokumenq/dokumenq.env"
SECRETS_DIR="/etc/dokumenq/secrets"
STATE_ROOT="/srv/dokumenq"
TLS_CERT="/etc/letsencrypt/live/${DOMAIN}/fullchain.pem"
TLS_KEY="/etc/letsencrypt/live/${DOMAIN}/privkey.pem"
HEALTHZ="http://127.0.0.1:8080/v1/healthz"

log() { printf '[bootstrap] %s\n' "$*"; }
die() { printf '[bootstrap] FAIL: %s\n' "$*" >&2; exit 1; }

need_root() { [ "$(id -u)" -eq 0 ] || die "run as root (sudo)"; }

# The script is root-executed from a checkout; refuse a dirty tree so the
# bytes running are the bytes a human can read (same rule as bin/bootstrap).
clean_checkout() {
    if git -C "${REPO_ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        [ -z "$(git -C "${REPO_ROOT}" status --porcelain)" ] ||
            die "checkout ${REPO_ROOT} has uncommitted changes; run from a clean clone"
        log "running from ${REPO_ROOT} @ $(git -C "${REPO_ROOT}" describe --always)"
    else
        log "not a git checkout — verify the script's provenance yourself"
    fi
}

# gen_secret <path> — create a root-only 0600 secret if absent; never overwrite
# (a re-run and a migrated box must keep existing credentials).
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

check_env_no_template() {
    if grep -q '^DOKUMENQ_[A-Z_]*=CHANGE_ME' "${ENV_FILE}"; then
        grep -n 'CHANGE_ME' "${ENV_FILE}" || true
        die "${ENV_FILE} still carries CHANGE_ME values; edit them (sudoedit ${ENV_FILE})"
    fi
}

ensure_user_and_dirs() {
    if ! id -u dokumenq >/dev/null 2>&1; then
        useradd --system --home-dir "${STATE_ROOT}" --shell /usr/sbin/nologin dokumenq
        log "created system user dokumenq"
    else
        log "kept existing user dokumenq"
    fi
    install -d -o dokumenq -g dokumenq -m 700 "${STATE_ROOT}"
    install -d -o root -g root -m 750 /etc/dokumenq
    install -d -o root -g root -m 700 "${SECRETS_DIR}"
    log "state root ${STATE_ROOT} (dokumenq 0700), /etc/dokumenq (0750), secrets (0700)"
}

ensure_secrets() {
    # The three files the unit LoadCredential=s (rotation adds
    # signing.key.previous later; the unit's rotation comment names it).
    gen_secret "${SECRETS_DIR}/signing.key"
    gen_secret "${SECRETS_DIR}/subject-tag.key"
    gen_secret "${SECRETS_DIR}/admin.token"
}

ensure_env() {
    local node_id base_url
    if [ -f "${ENV_FILE}" ]; then
        log "kept existing ${ENV_FILE}"
    else
        node_id="${DOKUMENQ_NODE_ID:-$(hostname -s)}"
        base_url="${DOKUMENQ_BASE_URL:-https://${DOMAIN}}"
        local tmp="${ENV_FILE}.new.$$"
        sed -e "s|^DOKUMENQ_NODE_ID=.*|DOKUMENQ_NODE_ID=${node_id}|" \
            -e "s|^DOKUMENQ_BASE_URL=.*|DOKUMENQ_BASE_URL=${base_url}|" \
            -e "s|^DOKUMENQ_TLS_CERT=.*|DOKUMENQ_TLS_CERT=${TLS_CERT}|" \
            -e "s|^DOKUMENQ_TLS_KEY=.*|DOKUMENQ_TLS_KEY=${TLS_KEY}|" \
            "${REPO_ROOT}/dokumenq/env/dokumenq.env.example" >"${tmp}"
        install -o root -g root -m 0600 "${tmp}" "${ENV_FILE}"
        rm -f "${tmp}"
        log "generated ${ENV_FILE} (node id '${node_id}', base URL ${base_url})"
        log "override before first run with DOKUMENQ_NODE_ID / DOKUMENQ_BASE_URL env vars"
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
        log "STEP (manual): in Cloudflare DNS, add an A record"
        log "  name 'dokumenq' -> this box's IPv4, DNS-only (grey cloud)"
        log "then re-run: $0 pre-merge"
        die "${DOMAIN} does not resolve to this box yet (certbot would fail)"
    fi
    if certbot certificates 2>/dev/null | grep -q "Domains: ${DOMAIN}"; then
        log "certbot already tracks ${DOMAIN}; waiting for ${TLS_CERT}"
        [ -r "${TLS_CERT}" ] || die "certbot knows ${DOMAIN} but ${TLS_CERT} is missing"
        return
    fi
    # The ACME path must be served from /var/www/html before the dokumenq
    # vhost exists (review-verified: gunbatte's block proxies unmatched
    # Hosts, so the packaged default site is what answers challenges).
    if nginx -T 2>/dev/null | grep -q 'acme-challenge'; then
        certbot certonly --webroot -w /var/www/html -d "${DOMAIN}" \
            --non-interactive --agree-tos --keep-until-expiring \
            || die "certbot webroot issuance failed; run it interactively: sudo certbot certonly --webroot -w /var/www/html -d ${DOMAIN}"
    else
        # Fallback (DEPLOY-reviewed): standalone issuance with nginx stop/start
        # hooks — brief downtime for every site on the box, hence explicit.
        printf '%s\n' "No ACME webroot handler found (packaged default site missing)."
        printf 'Fall back to standalone issuance? nginx stops for a few seconds. [y/N] '
        read -r answer
        case "${answer:-N}" in
            y | Y)
                certbot certonly --standalone -d "${DOMAIN}" --non-interactive --agree-tos \
                    --pre-hook "systemctl stop nginx" --post-hook "systemctl start nginx" \
                    || die "standalone issuance failed"
                ;;
            *)
                log "Self-signed alternative (unblocks the merge; replace after install):"
                log "  sudo install -d -m 755 /etc/letsencrypt/live/${DOMAIN}"
                log "  sudo openssl req -x509 -nodes -newkey rsa:2048 -days 1 \\"
                log "    -keyout ${TLS_KEY} -out ${TLS_CERT} -subj '/CN=${DOMAIN}'"
                log "  AFTER the PR installs and the service is up, swap in the real cert:"
                log "    sudo rm ${TLS_CERT} ${TLS_KEY}"
                log "    sudo certbot certonly --webroot -w /var/www/html -d ${DOMAIN}"
                log "  (a kept self-signed pair makes the kept-existing branch skip real"
                log "   issuance — removing it is what re-enables certbot)"
                die "no ACME path available; follow the printed fallback"
                ;;
        esac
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
    log "pre-merge complete. Next:"
    log "  1. merge the vps PR (the applier installs unit + vhost within ~15 min)"
    log "  2. sudo /var/lib/vps/repo/bin/bootstrap   # creates the dokumenq-deploy identity"
    log "  3. ship the binary via the deploy contract (dokumenq/README.md)"
    log "  4. $0 verify"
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
    # bare grep false-fails on a correctly provisioned file (box, 2026-11-11).
    if [ -f "${ENV_FILE}" ] && ! grep -q '^DOKUMENQ_[A-Z_]*=CHANGE_ME' "${ENV_FILE}"; then
        log "ok: env file present and edited"
    else
        printf '[bootstrap] FAIL: %s missing or still carries CHANGE_ME\n' "${ENV_FILE}" >&2; failed=1
    fi
    local secret
    for secret in signing.key subject-tag.key admin.token; do
        [ -s "${SECRETS_DIR}/${secret}" ] ||
            { printf '[bootstrap] FAIL: missing %s/%s (run: %s pre-merge)\n' "${SECRETS_DIR}" "${secret}" "$0" >&2; failed=1; }
    done
    check "binary deployed (/srv/dokumenq.app/dokumenq — ship via the deploy contract)" test -x /srv/dokumenq.app/dokumenq
    check "unit installed by the applier" test -f /etc/systemd/system/dokumenq.service
    check "unit enabled (applier's enable row)" systemctl is-enabled dokumenq.service
    check "vhost enabled" test -e /etc/nginx/sites-enabled/dokumenq.conf
    [ "${failed}" -eq 0 ] || die "prerequisites missing — fix the FAIL lines above, then re-run $0 verify"

    if ! systemctl is-active --quiet dokumenq.service; then
        log "service not active — starting it"
        systemctl start dokumenq.service
    fi
    # Type=simple reports active immediately, so probe the HEALTH ENDPOINT
    # with retries instead of systemd state (D29-2-B).
    local up=0
    for _ in $(seq 1 30); do
        if curl -fsS "${HEALTHZ}" >/dev/null 2>&1; then up=1; break; fi
        sleep 0.5
    done
    [ "${up}" -eq 1 ] ||
        die "loopback health never answered ${HEALTHZ} after 15s (journalctl -u dokumenq -n 50)"
    log "ok: service active, ${HEALTHZ} answers"
    if [ -x /srv/vps-ops/doctor.sh ]; then
        /srv/vps-ops/doctor.sh | grep -i dokumenq || log "note: doctor.sh printed nothing dokumenq-specific yet"
    fi
    if curl -fsS "https://${DOMAIN}/v1/healthz" >/dev/null 2>&1; then
        log "ok: public probe https://${DOMAIN}/v1/healthz"
    else
        log "note: public probe failed — acceptable if DNS/Cloudflare is still propagating"
    fi
    log "verify complete. Register the first consumer app: $0 register-app"
}

cmd_register_app() {
    need_root
    local body="${1:-{\}}"
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "${body}" | jq -e . >/dev/null || die "body is not valid JSON: ${body}"
    elif command -v python3 >/dev/null 2>&1; then
        printf '%s' "${body}" | python3 -m json.tool >/dev/null || die "body is not valid JSON: ${body}"
    fi
    [ -s "${SECRETS_DIR}/admin.token" ] || die "admin token missing — run $0 pre-merge first"
    printf 'POST %s\n' "${body}"
    # The bearer header is piped straight into curl via -H @- (curl >= 7.55):
    # the token never touches a file, an argv, or a /tmp inode, and no trap
    # cleanup can leak it.
    printf 'Authorization: Bearer %s\n' "$(cat "${SECRETS_DIR}/admin.token")" \
        | curl -fsS -X POST 'http://127.0.0.1:8081/v1/internal/admin/apps' \
            -H @- -H 'Content-Type: application/json' -d "${body}"
    printf '\n'
    log "the response's app secret is shown ONCE and only here:"
    log "  put it straight into the consuming app's secret store (a Cloudflare"
    log "  Worker secret for RumaQ) — never in chat, a repo, or an env file."
    log "  Rotate later: POST /v1/internal/admin/apps/<app_id>/rotate (DokumenQ API.md §5.8)."
}

case "${1:-}" in
    pre-merge) shift; cmd_pre_merge "$@" ;;
    verify) shift; cmd_verify "$@" ;;
    register-app) shift; cmd_register_app "$@" ;;
    *)
        sed -n '2,28p' "${BASH_SOURCE[0]}" | grep -E '^#(\s|$)' | sed 's/^#\s\?//'
        [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ] || {
            printf '[bootstrap] unknown command: %s\n' "${1:-<none>}" >&2
            exit 2
        }
        ;;
esac
