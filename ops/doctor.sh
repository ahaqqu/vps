#!/usr/bin/env bash
# ops/doctor.sh — read-only health sweep for the ahaqqu.com VPS.
#
# The canonical copy. The applier installs it at /srv/vps-ops/doctor.sh
# (root:root 0755); every app's post-deploy gate runs that one file, so there
# are no vendored duplicates to drift. docs/RESOURCES.md is the host inventory
# this sweep checks against.
#
# It checks the SHARED machinery — nginx config, sites-enabled hygiene, failed
# units, certificates, disk, expected listeners — without changing anything.
# Safe to run any time, as any user; checks that need root degrade to a
# warning instead of prompting (sudo -n only, never interactive).
#
#   bash ops/doctor.sh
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
        *)         note "nginx include: '${glob:-?}' is the bare glob — one stray file in sites-enabled/ breaks the whole box; narrowing it to 'sites-enabled/*.conf' is the MACHINE.md hardening" ;;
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
for unit in gunbatte.service kajianq-api.service kajianq-cron.timer kajianq-backup.timer; do
    if systemctl cat "$unit" >/dev/null 2>&1; then
        state="$(systemctl is-active "$unit" 2>/dev/null || true)"
        if [ "$state" = "active" ] || [ "$state" = "waiting" ]; then
            log "$unit: active"
        else
            bad "$unit: state '$state'"
        fi
    elif [ "$unit" = "gunbatte.service" ] || [ "$unit" = "kajianq-api.service" ]; then
        bad "$unit: not installed (MACHINE.md says it should be)"
    else
        note "$unit: not installed (kajianq's timers — re-run its apply.sh if the box should have them)"
    fi
done

# rumaq-scraper.timer ships installed-but-disabled on purpose: enabling it is
# the RumaQ go-live switch, so disabled is a note, not a failure. Once enabled
# it must be active/waiting like any other timer; any other enablement state
# (masked, static, …) is deliberate and must be surfaced, not mistaken for
# go-live-pending.
if systemctl cat rumaq-scraper.timer >/dev/null 2>&1; then
    enabled_state="$(systemctl is-enabled rumaq-scraper.timer 2>/dev/null || true)"
    case "$enabled_state" in
        disabled)
            note "rumaq-scraper.timer: installed but not enabled (go-live pending — run RumaQ's provision-vps.sh --enable-timer)"
            ;;
        enabled)
            state="$(systemctl is-active rumaq-scraper.timer 2>/dev/null || true)"
            if [ "$state" = "active" ] || [ "$state" = "waiting" ]; then
                log "rumaq-scraper.timer: active"
            else
                bad "rumaq-scraper.timer: state '$state'"
            fi
            ;;
        *)
            note "rumaq-scraper.timer: unexpected enablement state '${enabled_state:-unknown}' — expected enabled (go-live) or disabled (pending)"
            ;;
    esac
else
    note "rumaq-scraper.timer: not installed (run RumaQ's provision-vps.sh if the box should have it)"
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
    note "certbot: could not list certificates without root — run 'sudo bash provision/vps/doctor.sh' for the cert check"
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

# --- expected loopback listeners (from MACHINE.md) --------------------------------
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
# Response-level check behind the port: kajianq's own health endpoint
# (MACHINE.md). Only meaningful when the port answered above.
if echo "$listeners" | grep -q ":8787\$"; then
    if curl -fsS -m 5 http://127.0.0.1:8787/v1/health >/dev/null 2>&1; then
        log "kajianq API: /v1/health answers ok"
    else
        bad "kajianq API: 8787 is listening but /v1/health fails"
    fi
fi

echo
echo "── $ok ok · $warn warnings · $fail failures ──"
[ "$fail" -eq 0 ]
