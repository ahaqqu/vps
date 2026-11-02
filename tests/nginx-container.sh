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
trap 'docker rm -f kajianq-body >/dev/null 2>&1 || true; rm -rf "${WORK}"' EXIT

command -v docker >/dev/null 2>&1 ||
    { printf 'nginx-container: docker is required for this gate\n' >&2; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
    -subj "/CN=chat.example.org" \
    -keyout "${WORK}/privkey.pem" -out "${WORK}/fullchain.pem" >/dev/null 2>&1

# The spill directories the kajianq site declares, at their live paths: on the
# box the applier's `dir` rows create them before nginx reloads, so `nginx -t`
# must be asked with them present. 0777 lets the unprivileged container user
# write them in the behavioural case at the end of this file.
mkdir -p "${WORK}/body-temp" "${WORK}/proxy-temp"
chmod 0777 "${WORK}/body-temp" "${WORK}/proxy-temp"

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
    docker run --rm --entrypoint /usr/sbin/nginx \
        -v "${WORK}:/w:ro" \
        -v "${WORK}/body-temp:/var/lib/kajianq/nginx-client-body" \
        -v "${WORK}/proxy-temp:/var/lib/kajianq/nginx-proxy" \
        "${IMAGE}" -t -c "/w/nginx-${site}.conf" -p /w ||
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

# --- the body spill path -----------------------------------------------------
#
# nginx writes a request body larger than client_body_buffer_size to
# client_body_temp_path, and a response larger than its proxy buffers to
# proxy_temp_path. A path the worker user cannot write means nginx answers its
# own 500 HTML before the API sees the request, so the site declares both under
# the project's /var/lib/kajianq namespace (manifest `dir` rows, www-data 0700)
# instead of the packaged shared /var/lib/nginx tree. This case asserts the
# declaration and then exercises it against the real nginx: a body over the
# in-memory buffer reaches the upstream when the declared directory is
# writable, the same body answers the proxy 500 when it is not, and a body over
# client_max_body_size answers the API's JSON error shape rather than HTML.

site="${WORK}/site-kajianq.conf"
for declared in \
    'client_body_temp_path[[:space:]]+/var/lib/kajianq/nginx-client-body;' \
    'proxy_temp_path[[:space:]]+/var/lib/kajianq/nginx-proxy;' \
    'error_page 413 = @payload_too_large;'
do
    grep -qE "${declared}" "${site}" ||
        { printf 'nginx-container: kajianq site does not declare %s\n' "${declared}" >&2; exit 1; }
done

# The container runs unprivileged (uid 65534) so an unwritable directory is a
# real refusal rather than something root can bypass.
chmod 755 "${WORK}"
chmod 644 "${WORK}/privkey.pem"
# The image's /var/log/nginx is root-owned; the spill paths under test stay
# exactly as rendered.
sed 's|/var/log/nginx/kajianq|/tmp/kajianq|g' "${site}" >"${WORK}/site-kajianq-run.conf"

cat >"${WORK}/nginx-body.conf" <<'CONF'
worker_processes 1;
pid /tmp/nginx.pid;
error_log stderr;
events {}
http {
    client_body_temp_path /tmp/http-client-body;
    proxy_temp_path /tmp/http-proxy;
    fastcgi_temp_path /tmp/http-fastcgi;
    uwsgi_temp_path /tmp/http-uwsgi;
    scgi_temp_path /tmp/http-scgi;
    include /w/site-kajianq-run.conf;
    server {
        listen 127.0.0.1:8787;
        location / { default_type application/json; return 200 '{"upstream":"ok"}'; }
    }
}
CONF

# 32 KiB: comfortably over the 8 KiB in-memory buffer under either protocol.
{ printf '{"message":"'; head -c 32768 /dev/zero | tr '\0' 'a'; printf '"}'; } \
    >"${WORK}/large-body.json"
# 1 MiB + 1: over client_max_body_size, refused by the proxy itself.
{ printf '{"message":"'; head -c 1048576 /dev/zero | tr '\0' 'a'; printf '"}'; } \
    >"${WORK}/oversize-body.json"

start_site() { # $1: ":ro" for an unwritable body directory, "" otherwise
    docker rm -f kajianq-body >/dev/null 2>&1 || true
    docker run -d --name kajianq-body --user 65534:65534 \
        -v "${WORK}:/w:ro" \
        -v "${WORK}/body-temp:/var/lib/kajianq/nginx-client-body$1" \
        -v "${WORK}/proxy-temp:/var/lib/kajianq/nginx-proxy" \
        -p 127.0.0.1::443 "${IMAGE}" \
        /usr/sbin/nginx -c /w/nginx-body.conf -p /w -g 'daemon off;' >/dev/null
}

site_url() {
    printf 'https://127.0.0.1:%s' "$(docker port kajianq-body 443/tcp | head -1 | sed 's/.*://')"
}

wait_site() {
    local url
    url="$(site_url)"
    for _ in $(seq 1 50); do
        if curl -k -sS -o /dev/null --max-time 1 "${url}/v1/health" 2>/dev/null; then
            return 0
        fi
        sleep 0.2
    done
    printf 'nginx-container: the kajianq site container did not start\n' >&2
    docker logs kajianq-body >&2 || true
    exit 1
}

post() { # $1: url, $2: body file, $3: response file
    curl -k -sS -o "$3" -w '%{http_code}' \
        -H 'Content-Type: application/json' \
        --data-binary @"$2" "$1/v1/chat"
}

start_site ""
wait_site
url="$(site_url)"
status="$(post "${url}" "${WORK}/large-body.json" "${WORK}/large-response")"
if [ "${status}" != "200" ] || ! grep -q '"upstream":"ok"' "${WORK}/large-response"; then
    printf 'nginx-container: a 32 KiB body did not reach the upstream (status %s)\n' "${status}" >&2
    docker logs kajianq-body >&2 || true
    exit 1
fi

status="$(post "${url}" "${WORK}/oversize-body.json" "${WORK}/oversize-response")"
if [ "${status}" != "413" ] || ! grep -q '"error":"payload_too_large"' "${WORK}/oversize-response"; then
    printf 'nginx-container: an over-limit body did not answer the JSON 413 (status %s)\n' "${status}" >&2
    cat "${WORK}/oversize-response" >&2 || true
    exit 1
fi

# Negative control: the same body, same site, unwritable client-body directory.
start_site ":ro"
wait_site
status="$(post "$(site_url)" "${WORK}/large-body.json" "${WORK}/readonly-response")"
if [ "${status}" != "500" ] || ! grep -q 'Internal Server Error' "${WORK}/readonly-response"; then
    printf 'nginx-container: the unwritable body path control did not answer the proxy 500 (status %s)\n' "${status}" >&2
    cat "${WORK}/readonly-response" >&2 || true
    exit 1
fi
docker rm -f kajianq-body >/dev/null 2>&1 || true

printf 'nginx-container: OK\n'
