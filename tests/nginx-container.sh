#!/usr/bin/env bash
# tests/nginx-container.sh — validate every rendered nginx site with the real
# nginx, in a container.
#
# The applier validates on the box with the host's own nginx; this is the same
# question asked in CI, where no nginx is installed: render each site with test
# values, wrap it in the same minimal main config the applier generates, and run
# `nginx -t`. The negative control at the end proves the gate is not vacuous —
# a config with a bogus directive must fail.
#
# KajianQ's site is rendered (cert-only); homepage's and gunbatte's are rendered
# once (certbot owns the live TLS half). The gate still exercises the template,
# because a malformed HTTP-only block fails nginx -t just as loudly.
#
# The wrapper shape must stay in step with validate_nginx() in bin/apply.

set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="nginx:1.27-alpine"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vps-nginx.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT

command -v docker >/dev/null 2>&1 ||
    { printf 'nginx-container: docker is required for this gate\n' >&2; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
    -subj "/CN=chat.example.org" \
    -keyout "${WORK}/privkey.pem" -out "${WORK}/fullchain.pem" >/dev/null 2>&1

render_site() {
    case "$1" in
        kajianq)
            sed \
                -e 's|__KAJIANQ_DOMAIN__|chat.example.org|g' \
                -e 's|__KAJIANQ_TLS_CERT__|/w/fullchain.pem|g' \
                -e 's|__KAJIANQ_TLS_KEY__|/w/privkey.pem|g' \
                -e 's|__KAJIANQ_API_UPSTREAM__|http://127.0.0.1:8787|g' \
                "${REPO}/kajianq/nginx/kajianq.conf"
            ;;
        homepage)
            sed -e 's|__HOMEPAGE_DOMAIN__|homepage.example.org|g' \
                "${REPO}/homepage/nginx/homepage.conf"
            ;;
        gunbatte)
            sed \
                -e 's|__GUNBATTE_GAME_HOST__|play.gunbatte.example.org|g' \
                -e 's|__GUNBATTE_SITE_HOST__|gunbatte.example.org|g' \
                -e 's|__GUNBATTE_PORT__|8321|g' \
                -e 's|__GUNBATTE_WEB_ROOT__|/w/gunbatte-site|g' \
                "${REPO}/gunbatte/nginx/gunbatte.conf"
            ;;
        *)
            printf 'nginx-container: unknown site %s\n' "$1" >&2
            exit 1
            ;;
    esac
}

for site in kajianq homepage gunbatte; do
    render_site "${site}" >"${WORK}/site-${site}.conf"
    if grep -qE '__[A-Z][A-Z0-9_]*__' "${WORK}/site-${site}.conf"; then
        printf 'nginx-container: rendered %s site still carries a placeholder\n' "${site}" >&2
        exit 1
    fi
    cat >"${WORK}/nginx-${site}.conf" <<EOF
worker_processes 1;
pid /tmp/nginx.pid;
error_log stderr;
events {}
http {
    include /w/site-${site}.conf;
}
EOF
    docker run --rm --entrypoint /usr/sbin/nginx -v "${WORK}:/w:ro" "${IMAGE}" \
        -t -c "/w/nginx-${site}.conf" -p /w ||
        { printf 'nginx-container: nginx -t rejected the %s site\n' "${site}" >&2; exit 1; }
done

# Falsification: a config with a directive nginx does not know must be rejected
# by the same invocation, or the green above proves nothing.
cp "${WORK}/site-homepage.conf" "${WORK}/site.broken.conf"
printf '\nbogus_directive on;\n' >>"${WORK}/site.broken.conf"
sed 's|/w/site-homepage.conf|/w/site.broken.conf|' \
    "${WORK}/nginx-homepage.conf" >"${WORK}/nginx.broken.conf"
if docker run --rm --entrypoint /usr/sbin/nginx -v "${WORK}:/w:ro" "${IMAGE}" \
    -t -c /w/nginx.broken.conf -p /w >/dev/null 2>&1; then
    printf 'nginx-container: the negative control passed — the gate is vacuous\n' >&2
    exit 1
fi

printf 'nginx-container: OK\n'
