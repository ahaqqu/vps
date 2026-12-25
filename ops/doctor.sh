#!/usr/bin/env bash
# ops/doctor.sh — read-only health sweep for the ahaqqu.com VPS.
#
# The canonical copy. The applier installs it at /srv/vps-ops/doctor.sh
# (root:root 755; docs/DEPLOY.md records the posture); the KajianQ, RumaQ and
# gunbatte post-deploy gates run that one file, so there are no vendored
# duplicates to drift. docs/RESOURCES.md is the host inventory — including the
# DNS zone table — this sweep checks against.
#
# It checks the SHARED machinery — nginx config, sites-enabled hygiene, failed
# units, certificates, public DNS, disk, expected listeners — without changing
# anything. Safe to run any time, as any user; checks that need root degrade to
# a warning instead of prompting (sudo -n only, never interactive).
#
#   bash /srv/vps-ops/doctor.sh
# Exit code: 0 = healthy (warnings allowed), 1 = something needs a human.

set -uo pipefail

# Paths are overridable so the sweep can be exercised against a fake tree in
# tests; on the box the defaults are what you want.
enabled="${DOCTOR_SITES_ENABLED:-/etc/nginx/sites-enabled}"
nginx_conf="${DOCTOR_NGINX_CONF:-/etc/nginx/nginx.conf}"
replays="${DOCTOR_GUNBATTE_REPLAYS:-/home/kajianq-deploy/gunbatte/replays}"
# The nginx binary is /usr/sbin/nginx on Debian, which is NOT on the deploy
# identity's PATH — and sudoers grants match absolute paths, so the resolved
# path is used everywhere (the grant carries /usr/sbin/nginx -t).
NGINX_BIN="${DOCTOR_NGINX_BIN:-$(command -v nginx 2>/dev/null || echo /usr/sbin/nginx)}"

ok=0; warn=0; fail=0
log()  { printf '\033[32m✓\033[0m %s\n' "$*"; ok=$((ok+1)); }
note() { printf '\033[33m!\033[0m %s\n' "$*"; warn=$((warn+1)); }
bad()  { printf '\033[31m✗\033[0m %s\n' "$*"; fail=$((fail+1)); }

echo "── $(hostname) · $(date '+%Y-%m-%d %H:%M %Z') · up $(uptime -p 2>/dev/null | sed 's/up //') ──"

# --- nginx config test -----------------------------------------------------------
# Order matters: the read-only grant is the intended path; a bare unprivileged
# run only works for root or a permissive box. A failure for lack of privilege
# is a warning (tls keys are 0600); a syntactically broken config is a failure —
# the distinction decides whether the post-deploy gates block or degrade.
if sudo -n "$NGINX_BIN" -t >/dev/null 2>&1; then
    log "nginx: config test passes (via sudo -n)"
elif "$NGINX_BIN" -t >/dev/null 2>&1; then
    log "nginx: config test passes"
else
    nt_err="$("$NGINX_BIN" -t 2>&1 || true)"
    if printf '%s' "$nt_err" | grep -qi "permission denied"; then
        note "nginx: config test unverifiable without root — grant this identity '/usr/sbin/nginx -t' (read-only) for the enforcing gate"
    elif ! command -v "$NGINX_BIN" >/dev/null 2>&1 && [ ! -x "$NGINX_BIN" ]; then
        bad "nginx: binary not found at $NGINX_BIN — set DOCTOR_NGINX_BIN or fix the box"
    else
        bad "nginx: config test FAILS — $(printf '%s' "$nt_err" | tail -n1)"
    fi
fi

# --- sites-enabled hygiene -------------------------------------------------------
# nginx includes every entry in sites-enabled/ as config; anything that is
# not an app site file (backups, editor temps) duplicates listeners box-wide.

if [ -d "$enabled" ]; then
    # Regular non-.conf FILES are strays (the .bak that duplicated every
    # listener). Directories and intentional non-.conf symlinks are not: a
    # distro's `default -> sites-available/default` symlink is a normal box
    # citizen and flagging it would train the operator to ignore this line.
    strays="$(find "$enabled" -mindepth 1 -maxdepth 1 ! -name '*.conf' -type f -printf '%f\n' 2>/dev/null)"
    if [ -n "$strays" ]; then
        bad "sites-enabled: non-.conf entries are parsed as config — move them out: $(echo "$strays" | tr '\n' ' ')"
    else
        log "sites-enabled: only .conf site files (nothing stray)"
    fi
    glob="$(grep -h 'include.*sites-enabled' "$nginx_conf" 2>/dev/null | tail -n1 | awk '{print $2}' | tr -d ';')"
    case "$glob" in
        *'.conf'*) log "nginx include: '$glob' — stray files cannot enter the config" ;;
        *)         note "nginx include: '${glob:-?}' is the bare glob — one stray file in sites-enabled/ breaks the whole box; narrowing it to 'sites-enabled/*.conf' is the shared rule in docs/RESOURCES.md" ;;
    esac
else
    bad "sites-enabled: $enabled does not exist"
fi

# --- systemd: failed units + the manifest's apps ---------------------------------
failed="$(systemctl --failed --no-legend --plain 2>/dev/null | grep -v '^$' || true)"
if [ -n "$failed" ]; then
    bad "systemd: failed units — $(echo "$failed" | tr '\n' '; ')"
else
    log "systemd: no failed units"
fi
for unit in gunbatte.service kajianq-api.service kajianq-cron.timer kajianq-backup.timer autq.service autq-staging.service autq-backup.timer autq-probe.timer rumaq-web-api.service rumaq-worker.service rumaq-backup.timer rumaq-v2-scheduled.timer; do
    if systemctl cat "$unit" >/dev/null 2>&1; then
        state="$(systemctl is-active "$unit" 2>/dev/null || true)"
        if [ "$state" = "active" ] || [ "$state" = "waiting" ]; then
            log "$unit: active"
        else
            bad "$unit: state '$state'"
        fi
    elif [ "$unit" = "gunbatte.service" ] || [ "$unit" = "kajianq-api.service" ] || [ "$unit" = "autq.service" ] || [ "$unit" = "autq-staging.service" ] || [ "$unit" = "rumaq-web-api.service" ] || [ "$unit" = "rumaq-worker.service" ]; then
        bad "$unit: not installed (docs/RESOURCES.md says it should be)"
    elif [ "$unit" = "rumaq-v2-scheduled.timer" ]; then
        note "$unit: not installed (re-run vps-apply if the box should have the v2 scheduled timer)"
    else
        note "$unit: not installed (kajianq's timers — re-run vps-apply if the box should have them)"
    fi
done

# RumaQ v2 Phase 0 (#761) pauses both legacy scrape entrypoints. Their unit
# files and state stay installed, but enabled or active is now the failure: it
# means a nightly schedule or queued on-demand scrape can still run.
for unit in rumaq-scraper.timer rumaq-scraper-agent.service; do
    if systemctl cat "$unit" >/dev/null 2>&1; then
        enabled_state="$(systemctl is-enabled "$unit" 2>/dev/null || true)"
        active_state="$(systemctl is-active "$unit" 2>/dev/null || true)"
        # The applier's pause predicate (svc_disable_now in bin/apply): only
        # enabled/enabled-runtime or active is a failure. A static unit has no
        # [Install] section, so it can never report "disabled" — inactive is
        # the pause it can hold.
        if [ "$enabled_state" != "enabled" ] && [ "$enabled_state" != "enabled-runtime" ] && [ "$active_state" != "active" ]; then
            log "$unit: not enabled and inactive (approved v2 Phase 0 pause)"
        else
            bad "$unit: expected not-enabled + inactive during the v2 pause; got ${enabled_state:-unknown} + ${active_state:-unknown}"
        fi
    else
        bad "$unit: not installed — the paused legacy unit and its rollback definition are missing"
    fi
done

# --- autq backup record -----------------------------------------------------------
# autq-backup.service writes an atomic status record to
# /var/lib/autq-ops/backup.status (0644 in a root-owned dir) on every run —
# pending before the risky work, ok/failed after. This is the §5 hard gate's
# evidence: a backup that has never run is a hope, not a backup. An `ok`
# record older than 48h means the nightly cadence has silently stopped; a
# missing record means it never started.
autq_status=/var/lib/autq-ops/backup.status
if [ -r "$autq_status" ]; then
    autq_backup_status="$(sed -n 's/^status=//p' "$autq_status" | head -1)"
    autq_backup_updated="$(sed -n 's/^updated_at=//p' "$autq_status" | head -1)"
    autq_backup_reason="$(sed -n 's/^reason=//p' "$autq_status" | head -1)"
    autq_backup_age_h=$(( ($(date +%s) - ${autq_backup_updated:-0}) / 3600 ))
    case "$autq_backup_status" in
        ok)
            if [ "$autq_backup_age_h" -le 48 ]; then
                log "autq-backup: last run ok (${autq_backup_age_h}h ago)"
            else
                bad "autq-backup: last ok run is ${autq_backup_age_h}h old — the nightly cadence has stopped"
            fi
            ;;
        pending)
            bad "autq-backup: a run started ${autq_backup_age_h}h ago and never finished (unit failed or hung)"
            ;;
        failed)
            bad "autq-backup: last run FAILED — ${autq_backup_reason:-no reason recorded}"
            ;;
        *)
            note "autq-backup: unexpected status '${autq_backup_status:-unknown}' in ${autq_status}"
            ;;
    esac
else
    bad "autq-backup: no status record — the backup has never run (paste /etc/autq/backup.env per autq/env/backup.env.example, then start autq-backup.service)"
fi

# --- rumaq backup record ----------------------------------------------------------
# rumaq-backup.service writes an atomic status record to
# /var/lib/rumaq-ops/backup.status (0644 in a root-owned dir) on every run —
# pending before the risky work, ok/failed after. An `ok` record older than
# 48h means the nightly cadence has silently stopped; a missing record means
# it never started.
rumaq_status="${DOCTOR_RUMAQ_BACKUP_STATUS:-/var/lib/rumaq-ops/backup.status}"
if [ -r "$rumaq_status" ]; then
    rumaq_backup_status="$(sed -n 's/^status=//p' "$rumaq_status" | head -1)"
    rumaq_backup_updated="$(sed -n 's/^updated_at=//p' "$rumaq_status" | head -1)"
    rumaq_backup_reason="$(sed -n 's/^reason=//p' "$rumaq_status" | head -1)"
    rumaq_backup_age_h=$(( ($(date +%s) - ${rumaq_backup_updated:-0}) / 3600 ))
    case "$rumaq_backup_status" in
        ok)
            if [ "$rumaq_backup_age_h" -le 48 ]; then
                log "rumaq-backup: last run ok (${rumaq_backup_age_h}h ago)"
            else
                bad "rumaq-backup: last ok run is ${rumaq_backup_age_h}h old — the nightly cadence has stopped"
            fi
            ;;
        pending)
            bad "rumaq-backup: a run started ${rumaq_backup_age_h}h ago and never finished (unit failed or hung)"
            ;;
        failed)
            bad "rumaq-backup: last run FAILED — ${rumaq_backup_reason:-no reason recorded}"
            ;;
        *)
            note "rumaq-backup: unexpected status '${rumaq_backup_status:-unknown}' in ${rumaq_status}"
            ;;
    esac
else
    bad "rumaq-backup: no status record — the backup has never run (paste /etc/rumaq-app/backup.env per rumaq/env/backup.env.example, then start rumaq-backup.service)"
fi

# --- rumaq v2 scheduled runner record ---------------------------------------------
# rumaq-v2-scheduled.service writes an atomic 0644 status record to
# /var/lib/rumaq-scraper/v2-scheduled.status on every non-dry-run tick:
# running at start, then ok / failed / budget_aborted / sentinel_tripped.
# Thu/Fri weekly cadence leaves at most 144h between normal ticks; 192h gives
# 48h grace. A missing file before the first tick is a warning (not a failure)
# so initial apply stays green until the first scheduled or manual run.
rumaq_v2_status="${DOCTOR_RUMAQ_V2_SCHEDULED_STATUS:-/var/lib/rumaq-scraper/v2-scheduled.status}"
if [ -r "$rumaq_v2_status" ]; then
    rumaq_v2_state="$(sed -n 's/^status=//p' "$rumaq_v2_status" | head -1)"
    rumaq_v2_updated="$(sed -n 's/^updated_at=//p' "$rumaq_v2_status" | head -1)"
    rumaq_v2_reason="$(sed -n 's/^reason=//p' "$rumaq_v2_status" | head -1)"
    case "$rumaq_v2_updated" in ''|*[!0-9]*) rumaq_v2_updated=0 ;; esac
    rumaq_v2_age_h=$(( ($(date +%s) - 10#$rumaq_v2_updated) / 3600 ))
    case "$rumaq_v2_state" in
        ok)
            if [ "$rumaq_v2_age_h" -le 192 ]; then
                log "rumaq-v2-scheduled: last run ok (${rumaq_v2_age_h}h ago, ${rumaq_v2_reason:-ok})"
            else
                bad "rumaq-v2-scheduled: last ok run is ${rumaq_v2_age_h}h old (>192h) — the weekly schedule has stopped"
            fi
            ;;
        running)
            if [ "$rumaq_v2_age_h" -le 4 ]; then
                log "rumaq-v2-scheduled: run in progress (${rumaq_v2_age_h}h elapsed)"
            else
                bad "rumaq-v2-scheduled: run stuck in running for ${rumaq_v2_age_h}h (>4h) — check journalctl -u rumaq-v2-scheduled.service"
            fi
            ;;
        failed|budget_aborted|sentinel_tripped)
            bad "rumaq-v2-scheduled: last run ${rumaq_v2_state} — ${rumaq_v2_reason:-no reason recorded}"
            ;;
        *)
            note "rumaq-v2-scheduled: unexpected status '${rumaq_v2_state:-unknown}' in ${rumaq_v2_status}"
            ;;
    esac
else
    note "rumaq-v2-scheduled: no status record yet (${rumaq_v2_status}) — expected until the first tick runs"
fi

# --- autq instance isolation (audit 2026-11-15) -----------------------------------
# systemd:staging-and-prod-units-share-user-autq: both units once declared
# User=autq, so a staging compromise could read production's identity store.
# Installed truth, not repo truth: the INSTALLED units must declare distinct
# users and the two state roots distinct owners. Read-only and unprivileged;
# silent while either instance is not installed yet.
if systemctl cat autq.service >/dev/null 2>&1 && systemctl cat autq-staging.service >/dev/null 2>&1; then
    autq_prod_user="$(systemctl show -p User --value autq.service 2>/dev/null || true)"
    autq_staging_user="$(systemctl show -p User --value autq-staging.service 2>/dev/null || true)"
    if [ -n "$autq_prod_user" ] && [ -n "$autq_staging_user" ] && [ "$autq_prod_user" != "$autq_staging_user" ]; then
        log "autq isolation: units run as $autq_prod_user / $autq_staging_user (distinct)"
    else
        bad "autq isolation: unit users '${autq_prod_user:-?}' and '${autq_staging_user:-?}' are not distinct — systemd:staging-and-prod-units-share-user-autq"
    fi
    autq_prod_owner="$(stat -c '%U:%G' /var/lib/autq 2>/dev/null || true)"
    autq_staging_owner="$(stat -c '%U:%G' /var/lib/autq-staging 2>/dev/null || true)"
    if [ -n "$autq_prod_owner" ] && [ -n "$autq_staging_owner" ] && [ "$autq_prod_owner" != "$autq_staging_owner" ]; then
        log "autq isolation: state roots owned $autq_prod_owner / $autq_staging_owner (distinct)"
    else
        bad "autq isolation: state-root owners '${autq_prod_owner:-?}' and '${autq_staging_owner:-?}' are not distinct — systemd:staging-and-prod-units-share-user-autq"
    fi
fi

# --- certificates ----------------------------------------------------------------
certs="$(sudo -n certbot certificates 2>/dev/null || certbot certificates 2>/dev/null || true)"
if [ -n "$certs" ]; then
    # Expiry lines read: "Expiry Date: 2026-01-01 11:20:33+00:00 (VALID: 12 days)"
    expiring="$(echo "$certs" | awk '/Certificate Name/{n=$3} /Expiry Date/{ if ($6 + 0 < 14) print n": "($6+0)" days left" }')"
    names="$(echo "$certs" | awk '/Certificate Name/{printf "%s ", $3}')"
    if [ -n "$expiring" ]; then
        note "certbot: renewing soon — $expiring (the renew timer should handle it)"
    else
        log "certbot: lineages present, none inside 14 days ($names)"
    fi
else
    note "certbot: could not list certificates without root — run 'sudo bash /srv/vps-ops/doctor.sh' for the cert check"
fi

# --- public DNS (the zone is hand-managed; this is the look nobody took) --------
# 2026-10-25: the ahaqqu.com zone was re-created in Cloudflare and every
# subdomain had to be typed back in by hand. The gunbatte pair was missed and
# both hostnames answered NXDOMAIN for four days — the box healthy, the certs
# valid, every deploy green — because nothing in the pipeline resolved a name.
# This is that check. It follows the DNS table in docs/RESOURCES.md, not guesswork:
#   direct   — served by THIS box; must resolve to this box's IPv4
#   resolved — behind the Cloudflare proxy or off-box (Worker/Pages); must resolve
# NXDOMAIN is a failure: no migration deletes a live name (a cutover moves it),
# so an absent name is always an outage. A name pointing at a different IPv4 is
# only a warning — that is what a migration looks like halfway through — and an
# unreachable resolver warns instead of failing, so the box's own DNS trouble
# can never turn an honest deploy red.
box_ip4="${DOCTOR_BOX_IPV4:-$(hostname -I 2>/dev/null | awk '{print $1}')}"
if [ -z "${box_ip4:-}" ]; then
    # hostname -I needs the hostname itself to resolve; fall back to the
    # kernel's first global IPv4. Absolute paths because sbin is not on the
    # deploy identity's PATH (same reason NGINX_BIN is resolved up top).
    box_ip4="$({ /usr/sbin/ip -4 -o addr show scope global 2>/dev/null || /sbin/ip -4 -o addr show scope global 2>/dev/null; } | awk '{print $4}' | cut -d/ -f1 | head -n1)"
fi
dns_direct="${DOCTOR_DNS_DIRECT:-kajianq.ahaqqu.com gunbatte.ahaqqu.com play.gunbatte.ahaqqu.com dokumenq.ahaqqu.com autq.ahaqqu.com autq-staging.ahaqqu.com}"
dns_resolved="${DOCTOR_DNS_RESOLVED:-ahaqqu.com www.ahaqqu.com rumaq.ahaqqu.com rumaq-v1.ahaqqu.com tepuq.ahaqqu.com}"
dns_probe="${DOCTOR_DNS_PROBE:-one.one.one.one}"
resolve_v4() { getent ahostsv4 "$1" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ' | sed 's/ $//'; }
if [ -z "${box_ip4:-}" ]; then
    note "DNS: cannot read this box's IPv4 (hostname -I) — skipping the zone sweep"
elif [ -z "$(resolve_v4 "$dns_probe")" ]; then
    note "DNS: $dns_probe does not resolve either — resolver trouble on this box, not a zone problem (skipping the zone sweep)"
else
    for name in $dns_direct; do
        ips="$(resolve_v4 "$name")"
        if [ -z "$ips" ]; then
            bad "DNS: $name does not resolve — it is a direct name on this box, so it is down (docs/RESOURCES.md DNS table)"
        elif ! printf ' %s ' "$ips" | grep -qF " $box_ip4 "; then
            note "DNS: $name → $ips (not this box, $box_ip4) — mid-migration, or pointing at the wrong host"
        else
            log "DNS: $name → $box_ip4 (direct)"
        fi
    done
    for name in $dns_resolved; do
        ips="$(resolve_v4 "$name")"
        if [ -z "$ips" ]; then
            bad "DNS: $name does not resolve — it is listed in the docs/RESOURCES.md DNS table"
        else
            log "DNS: $name resolves ($(printf '%s' "$ips" | awk '{print $1}'))"
        fi
    done
fi

# --- disk + memory (disk is the scarce resource on this box) ---------------------
root_use="$(df --output=pcent / | tail -n1 | tr -dc '0-9')"
log "disk /: ${root_use}% used"
[ "$root_use" -ge 85 ] && bad "disk: / above 85% — gunbatte replays are the usual suspect"
if [ -d "$replays" ]; then
    replays_g="$(du -sB1G "$replays" 2>/dev/null | cut -f1 || echo 0)"
    if [ "${replays_g:-0}" -ge 5 ]; then
        note "gunbatte replays/: ${replays_g} GB (the retention sweep only runs at service restart — a restart will trim to the newest 100 matches)"
    else
        log "gunbatte replays/: ${replays_g} GB (under the 5 GB heads-up)"
    fi
fi
mem_avail="$(free -m | awk '/^Mem:/{print $7}')"
log "memory: ${mem_avail} MB available"

# --- expected loopback listeners (from docs/RESOURCES.md) ---------------------
listeners="$(ss -tln 2>/dev/null | awk '{print $4}')"
check_port() { # $1 port, $2 what
    if echo "$listeners" | grep -q ":$1\$"; then
        log "listening: 127.0.0.1:$1 ($2)"
    else
        bad "listening: 127.0.0.1:$1 ($2) is NOT listening"
    fi
}
check_port 8321 "gunbatte game server"
check_port 8787 "kajianq API"
check_port 5432 "postgres (kajianq)"
check_port 8090 "autq (production)"
check_port 8091 "autq-staging"
check_port 8095 "rumaq-app web API"
# Response-level check behind the port: kajianq's own health endpoint
# (docs/RESOURCES.md). Only meaningful when the port answered above.
if echo "$listeners" | grep -q ":8787\$"; then
    if curl -fsS -m 5 http://127.0.0.1:8787/v1/health >/dev/null 2>&1; then
        log "kajianq API: /v1/health answers ok"
    else
        bad "kajianq API: 8787 is listening but /v1/health fails"
    fi
fi
if echo "$listeners" | grep -q ":8090\$"; then
    if curl -fsS -m 5 http://127.0.0.1:8090/healthz >/dev/null 2>&1; then
        log "autq: /healthz answers ok"
    else
        bad "autq: 8090 is listening but /healthz fails"
    fi
fi
if echo "$listeners" | grep -q ":8091\$"; then
    if curl -fsS -m 5 http://127.0.0.1:8091/healthz >/dev/null 2>&1; then
        log "autq-staging: /healthz answers ok"
    else
        bad "autq-staging: 8091 is listening but /healthz fails"
    fi
fi
if echo "$listeners" | grep -q ":8095\$"; then
    if curl -fsS -m 5 http://127.0.0.1:8095/readyz >/dev/null 2>&1; then
        log "rumaq-app: /readyz answers ok"
    else
        bad "rumaq-app: 8095 is listening but /readyz fails"
    fi
fi
# The v2 app & API public face (RumaQ #767): Cloudflare-proxied + Full (strict)
# TLS through the nginx site to the same 8095 app that answered above. A
# failure names site, certificate, Cloudflare, or app.
if curl -fsS -m 5 "https://${DOCTOR_RUMAQ_V2_HOST:-rumaq.ahaqqu.com}/healthz" >/dev/null 2>&1; then
    log "rumaq: https /healthz answers ok"
else
    bad "rumaq: https /healthz fails (site, certificate, Cloudflare or app)"
fi

echo
echo "── $ok ok · $warn warnings · $fail failures ──"
[ "$fail" -eq 0 ]
