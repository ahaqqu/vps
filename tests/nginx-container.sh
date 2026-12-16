#!/usr/bin/env bash
# tests/nginx-container.sh — validate every rendered nginx site with the real
# nginx, in a container.
#
# The applier validates on the box with the host's own nginx; this is the same
# question asked in CI, where no nginx is installed: render each site with test
# values, wrap it in the main config bin/lib/nginx.sh emits — the production
# wrapper, not a copy of its shape — and run `nginx -t`. The negative control at
# the end proves the gate is not vacuous: a config with a bogus directive must
# fail.
#
# The image is the Debian variant on purpose. It carries `www-data` as uid 33
# while compiling nginx to run as `nginx` (uid 101) when no `user` is named,
# exactly like the host's package, so the wrapper's `user www-data` line is
# falsifiable: uid 33 with it, 101 without.
#
# KajianQ's site is rendered (cert-only); homepage's and gunbatte's are rendered
# once (certbot owns the live TLS half). The gate still exercises the template,
# because a malformed HTTP-only block fails nginx -t just as loudly.

set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="nginx:1.27"
NAME="kajianq-body-$$"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vps-nginx.XXXXXX")"

# shellcheck source=bin/lib/nginx.sh
. "${REPO}/bin/lib/nginx.sh"

cleanup() {
    docker rm -f "${NAME}" >/dev/null 2>&1 || true
    # The ownership cases chown bind-mounted directories to the worker uid; hand
    # them back to the host user so `rm -rf` can descend into them.
    docker run --rm -v "${WORK}:/w" --entrypoint /bin/chown "${IMAGE}" \
        -R "$(id -u):$(id -g)" /w >/dev/null 2>&1 || true
    rm -rf "${WORK}" || true
}
trap cleanup EXIT

command -v docker >/dev/null 2>&1 ||
    { printf 'nginx-container: docker is required for this gate\n' >&2; exit 1; }

fail() {
    printf 'nginx-container: %s\n' "$*" >&2
    exit 1
}

openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
    -subj "/CN=chat.example.org" \
    -keyout "${WORK}/privkey.pem" -out "${WORK}/fullchain.pem" >/dev/null 2>&1
# The behavioural case runs nginx as the worker uid, so the tree it reads must be
# world-readable; no secret lives in this throwaway directory.
chmod 755 "${WORK}"
chmod 644 "${WORK}/privkey.pem" "${WORK}/fullchain.pem"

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
        dokumenq)
            sed \
                -e 's|__DOKUMENQ_TLS_CERT__|/w/fullchain.pem|g' \
                -e 's|__DOKUMENQ_TLS_KEY__|/w/privkey.pem|g' \
                "${REPO}/dokumenq/nginx/dokumenq.conf"
            ;;
        autq)
            sed \
                -e 's|__AUTQ_TLS_CERT__|/w/fullchain.pem|g' \
                -e 's|__AUTQ_TLS_KEY__|/w/privkey.pem|g' \
                "${REPO}/autq/nginx/autq.conf"
            ;;
        autq-staging)
            sed \
                -e 's|__AUTQ_STAGING_TLS_CERT__|/w/fullchain.pem|g' \
                -e 's|__AUTQ_STAGING_TLS_KEY__|/w/privkey.pem|g' \
                "${REPO}/autq-staging/nginx/autq-staging.conf"
            ;;
        rumaq-v2)
            sed \
                -e 's|__RUMAQ_DOMAIN__|rumaq.example.org|g' \
                -e 's|__RUMAQ_TLS_CERT__|/w/fullchain.pem|g' \
                -e 's|__RUMAQ_TLS_KEY__|/w/privkey.pem|g' \
                "${REPO}/rumaq/nginx/rumaq-v2.conf"
            ;;
        *)
            fail "unknown site $1"
            ;;
    esac
}

# The shared packaged temp tree, mounted empty: a wrapper that declared no temp
# paths of its own would make `nginx -t` create and chown the leaves under
# /var/lib/nginx instead of the validation prefix. The uid assertion is what
# makes that visible (an untouched mount keeps its host owner).
mkdir -p "${WORK}/shared-body"
host_uid="$(id -u)"
# The kajianq site names absolute spill paths, so validating it needs those
# directories present exactly as the applier's `dir` rows leave them on the box
# (the applier's precondition). They are chowned to the worker later; the
# behavioural case starts from the installed posture.
mkdir -p "${WORK}/body-temp" "${WORK}/proxy-temp"

for site in kajianq homepage gunbatte dokumenq autq autq-staging rumaq-v2; do
    render_site "${site}" >"${WORK}/site-${site}.conf"
    if grep -qE '__[A-Z][A-Z0-9_]*__' "${WORK}/site-${site}.conf"; then
        fail "rendered ${site} site still carries a placeholder"
    fi
    nginx_validator_conf "/tmp/validate-${site}" "/w/site-${site}.conf" >"${WORK}/nginx-${site}.conf"
    site_command='mkdir -p /tmp/validate-'"${site}"' && /usr/sbin/nginx -t -c /w/nginx-'"${site}"'.conf -p /tmp/validate-'"${site}"''
    case "${site}" in
        kajianq)
            site_mount=(
                -v "${WORK}/body-temp:/var/lib/kajianq/nginx-client-body"
                -v "${WORK}/proxy-temp:/var/lib/kajianq/nginx-proxy"
            )
            ;;
        homepage)
            # No site temp path: every configured temp path is the wrapper's, so
            # all five must land under the prefix and the shared tree must stay
            # as mounted.
            site_command="${site_command} && for d in client-body proxy fastcgi uwsgi scgi; do test -d /tmp/validate-homepage/\$d || { echo \"validation did not create /tmp/validate-homepage/\$d\" >&2; exit 9; }; done"
            site_mount=(--mount "type=bind,source=${WORK}/shared-body,target=/var/lib/nginx/body")
            ;;
        *)
            site_mount=()
            ;;
    esac
    docker run --rm --entrypoint /bin/sh \
        -v "${WORK}:/w:ro" "${site_mount[@]}" \
        "${IMAGE}" -c "${site_command}" ||
        fail "nginx -t rejected the ${site} site"
    if [ "${site}" = homepage ]; then
        [ "$(stat -c '%u' "${WORK}/shared-body")" = "${host_uid}" ] ||
            fail "validating the homepage site touched /var/lib/nginx/body"
    fi
done

# Falsification: a config with a directive nginx does not know must be rejected
# by the same invocation, or the green above proves nothing.
cp "${WORK}/site-homepage.conf" "${WORK}/site.broken.conf"
printf '\nbogus_directive on;\n' >>"${WORK}/site.broken.conf"
nginx_validator_conf /tmp/validate-broken /w/site.broken.conf >"${WORK}/nginx.broken.conf"
if docker run --rm --entrypoint /bin/sh -v "${WORK}:/w:ro" "${IMAGE}" \
    -c 'mkdir -p /tmp/validate-broken && /usr/sbin/nginx -t -c /w/nginx.broken.conf -p /tmp/validate-broken' >/dev/null 2>&1; then
    fail "the negative control passed — the gate is vacuous"
fi

# --- the validator's worker user ---------------------------------------------
#
# `nginx -t` re-owns every configured temp path — a site's `client_body_temp_path`
# and `proxy_temp_path` included — to the user it would run as. The wrapper names
# www-data (uid 33); unnamed, nginx uses its compile-time default (uid 101 on this
# image, `nobody` on Debian's package), which is what made the live spill path
# unwritable. Assert both halves against a real `nginx -t`: with the production
# wrapper the mounted site directories become 33, and the same wrapper with the
# `user` line stripped leaves them 101.
mkdir -p "${WORK}/owner-body" "${WORK}/owner-proxy"

nginx_validator_conf /tmp/validate /w/site-kajianq.conf >"${WORK}/nginx-owner.conf"
sed '/^user www-data;$/d' "${WORK}/nginx-owner.conf" >"${WORK}/nginx-owner-nouser.conf"
grep -qx 'user www-data;' "${WORK}/nginx-owner.conf" ||
    fail "the production validator wrapper does not name the worker user"

run_owner_check() { # $1: wrapper file, $2: expected owner uid
    docker run --rm --entrypoint /bin/sh \
        -v "${WORK}:/w:ro" \
        -v "${WORK}/owner-body:/var/lib/kajianq/nginx-client-body" \
        -v "${WORK}/owner-proxy:/var/lib/kajianq/nginx-proxy" \
        "${IMAGE}" -c "mkdir -p /tmp/validate && /usr/sbin/nginx -t -c /w/$1 -p /tmp/validate" ||
        fail "nginx -t rejected the site with $1"
    if [ "$(stat -c '%u' "${WORK}/owner-body")" != "$2" ]; then
        fail "nginx -t with $1 left the spill directory owned by uid $(stat -c '%u' "${WORK}/owner-body"), expected $2"
    fi
    if [ "$(stat -c '%u' "${WORK}/owner-proxy")" != "$2" ]; then
        fail "nginx -t with $1 left the proxy spill directory owned by uid $(stat -c '%u' "${WORK}/owner-proxy"), expected $2"
    fi
}

run_owner_check nginx-owner.conf 33
run_owner_check nginx-owner-nouser.conf 101

# --- the body spill path -----------------------------------------------------
#
# nginx writes a request body larger than client_body_buffer_size to
# client_body_temp_path, and a response larger than its proxy buffers to
# proxy_temp_path. A path the worker user cannot write means nginx answers its
# own 500 HTML before the API sees the request, so the site declares both under
# the project's /var/lib/kajianq namespace (manifest `dir` rows, www-data 0700)
# instead of the packaged shared /var/lib/nginx tree. This case starts the real
# site with the directories at their installed posture and exercises it: a body
# over the in-memory buffer reaches the upstream when the directory is writable,
# the same body answers the proxy 500 when it is not, and a body over
# client_max_body_size answers the API's JSON error shape and header posture.

site="${WORK}/site-kajianq.conf"
for declared in \
    'client_body_temp_path[[:space:]]+/var/lib/kajianq/nginx-client-body;' \
    'proxy_temp_path[[:space:]]+/var/lib/kajianq/nginx-proxy;' \
    'error_page 413 = @payload_too_large;'
do
    grep -qE "${declared}" "${site}" ||
        fail "kajianq site does not declare ${declared}"
done

# The installed posture: www-data:www-data 0700. Docker performs the chown so
# the host user running this gate needs no root.
mkdir -p "${WORK}/body-temp" "${WORK}/proxy-temp"
docker run --rm --entrypoint /bin/sh -v "${WORK}:/w" "${IMAGE}" -c \
    'chown 33:33 /w/body-temp /w/proxy-temp && chmod 700 /w/body-temp /w/proxy-temp' ||
    fail "could not set the spill directories to www-data:www-data 0700"

# The unprivileged run cannot write /var/log/nginx; the spill paths under test
# stay exactly as rendered.
sed 's|/var/log/nginx/kajianq|/tmp/kajianq|g' "${site}" >"${WORK}/site-kajianq-run.conf"
chmod 644 "${WORK}/site-kajianq-run.conf"

# The site proxies to loopback: the test upstream lives beside the rendered site
# in the same http-level include, because the two must share a network namespace.
cat >"${WORK}/site-kajianq-upstream.conf" <<'CONF'
include /w/site-kajianq-run.conf;
server {
    listen 127.0.0.1:8787;
    location / { default_type application/json; return 200 '{"upstream":"ok"}'; }
}
CONF
nginx_validator_conf /tmp/validate /w/site-kajianq-upstream.conf >"${WORK}/nginx-body.conf"

# 32 KiB: comfortably over the 8 KiB in-memory buffer under either protocol.
{ printf '{"message":"'; head -c 32768 /dev/zero | tr '\0' 'a'; printf '"}'; } \
    >"${WORK}/large-body.json"
# 1 MiB + 1: over client_max_body_size, refused by the proxy itself.
{ printf '{"message":"'; head -c 1048576 /dev/zero | tr '\0' 'a'; printf '"}'; } \
    >"${WORK}/oversize-body.json"

# Ownership must survive the validation pass the applier runs before the site is
# live: if this re-owns the directories to the compile-time default, the worker
# uid below cannot write them and the 32 KiB case turns into the live 500.
docker run --rm --entrypoint /bin/sh \
    -v "${WORK}:/w:ro" \
    -v "${WORK}/body-temp:/var/lib/kajianq/nginx-client-body" \
    -v "${WORK}/proxy-temp:/var/lib/kajianq/nginx-proxy" \
    "${IMAGE}" -c 'mkdir -p /tmp/validate && /usr/sbin/nginx -t -c /w/nginx-body.conf -p /tmp/validate' ||
    fail "nginx -t rejected the site before the behavioural case"
if [ "$(stat -c '%u' "${WORK}/body-temp")" != "33" ]; then
    fail "nginx -t re-owned the client-body directory to uid $(stat -c '%u' "${WORK}/body-temp")"
fi

start_site() { # $1: ":ro" for an unwritable body directory, "" otherwise
    docker rm -f "${NAME}" >/dev/null 2>&1 || true
    docker run -d --name "${NAME}" --user 33:33 \
        -v "${WORK}:/w:ro" \
        -v "${WORK}/body-temp:/var/lib/kajianq/nginx-client-body$1" \
        -v "${WORK}/proxy-temp:/var/lib/kajianq/nginx-proxy" \
        -p 127.0.0.1::443 "${IMAGE}" \
        /bin/sh -c 'mkdir -p /tmp/validate && exec /usr/sbin/nginx -c /w/nginx-body.conf -p /tmp/validate -g "daemon off;"' >/dev/null
}

site_url() {
    printf 'https://127.0.0.1:%s' "$(docker port "${NAME}" 443/tcp | head -1 | sed 's/.*://')"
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
    docker logs "${NAME}" >&2 || true
    exit 1
}

post() { # $1: url, $2: body file, $3: response file, $4: header file
    curl -k -sS -D "$4" -o "$3" -w '%{http_code} %{content_type}' \
        -H 'Content-Type: application/json' \
        --data-binary @"$2" "$1/v1/chat"
}

start_site ""
wait_site
url="$(site_url)"
read -r status ctype <<<"$(post "${url}" "${WORK}/large-body.json" "${WORK}/large-response" "${WORK}/large-headers")"
if [ "${status}" != "200" ] || ! grep -q '"upstream":"ok"' "${WORK}/large-response"; then
    printf 'nginx-container: a 32 KiB body did not reach the upstream (status %s)\n' "${status}" >&2
    docker logs "${NAME}" >&2 || true
    exit 1
fi

read -r status ctype <<<"$(post "${url}" "${WORK}/oversize-body.json" "${WORK}/oversize-response" "${WORK}/oversize-headers")"
if [ "${status}" != "413" ] || [ "${ctype}" != "application/json" ] ||
    ! grep -q '"error":"payload_too_large"' "${WORK}/oversize-response"; then
    printf 'nginx-container: an over-limit body did not answer the JSON 413 (status %s, type %s)\n' \
        "${status}" "${ctype}" >&2
    cat "${WORK}/oversize-response" >&2 || true
    exit 1
fi
# The named location is reached by an internal redirect and inherits no sibling's
# headers; the same set `location /` sets must be on this response.
for header in strict-transport-security x-content-type-options x-frame-options \
    content-security-policy permissions-policy cross-origin-opener-policy \
    cross-origin-resource-policy
do
    grep -qi "^${header}:" "${WORK}/oversize-headers" ||
        fail "the 413 response is missing ${header}"
done

# Negative control: the same body, same site, unwritable client-body directory.
start_site ":ro"
wait_site
read -r status ctype <<<"$(post "$(site_url)" "${WORK}/large-body.json" "${WORK}/readonly-response" "${WORK}/readonly-headers")"
if [ "${status}" != "500" ] || ! grep -q 'Internal Server Error' "${WORK}/readonly-response"; then
    printf 'nginx-container: the unwritable body path control did not answer the proxy 500 (status %s)\n' "${status}" >&2
    cat "${WORK}/readonly-response" >&2 || true
    exit 1
fi

# --- the dokumenq client-IP contract (DokumenQ issue #10) ----------------------
#
# The DokumenQ service keys its §5.7 per-IP rate limit and §5.5 audit rows on
# the client address carried in X-Forwarded-For — trusted ONLY because this
# vhost OVERWRITES the header with $remote_addr and the app's trust list is
# loopback-only. This case starts the real site with a capture upstream on
# the app port and proves the propagation shape end to end: a client-supplied
# (spoofed) header must NEVER survive the proxy, and the app side must see
# exactly one peer address — overwrite, not append, not passthrough. The two
# silent regressions (the directive removed, or flipped to
# $proxy_add_x_forwarded_for) both fail the assertion: with them, the header
# reaching the app is attacker-shaped, and per-client keying collapses back
# into whatever the request claimed.

# The unprivileged run cannot write /var/log/nginx; same treatment as the
# kajianq case above.
sed 's|/var/log/nginx/dokumenq|/tmp/dokumenq|g' "${WORK}/site-dokumenq.conf" \
    >"${WORK}/site-dokumenq-run.conf"
chmod 644 "${WORK}/site-dokumenq-run.conf"

# The capture upstream lives beside the rendered site in the same http-level
# include (one network namespace) on the app's real listener shape, echoing
# the forwarded header it received ($http_x_forwarded_for is the RAW header
# the upstream server block saw — empty when absent).
cat >"${WORK}/site-dokumenq-upstream.conf" <<'CONF'
include /w/site-dokumenq-run.conf;
server {
    listen 127.0.0.1:8080;
    location / { default_type text/plain; return 200 "xff=[$http_x_forwarded_for]"; }
}
CONF
nginx_validator_conf /tmp/validate-dq /w/site-dokumenq-upstream.conf >"${WORK}/nginx-dq.conf"

NAME_DQ="dokumenq-xff-$$"
docker rm -f "${NAME_DQ}" >/dev/null 2>&1 || true
docker run -d --name "${NAME_DQ}" --user 33:33 \
    -v "${WORK}:/w:ro" \
    -p 127.0.0.1::443 "${IMAGE}" \
    /bin/sh -c 'mkdir -p /tmp/validate-dq && exec /usr/sbin/nginx -c /w/nginx-dq.conf -p /tmp/validate-dq -g "daemon off;"' >/dev/null ||
    fail "the dokumenq site container did not start"

dq_url="$(printf 'https://127.0.0.1:%s' "$(docker port "${NAME_DQ}" 443/tcp | head -1 | sed 's/.*://')")"
for _ in $(seq 1 50); do
    if curl -k -sS -o /dev/null --max-time 1 "${dq_url}/v1/healthz" 2>/dev/null; then
        break
    fi
    sleep 0.2
done
curl -k -sS -o /dev/null --max-time 1 "${dq_url}/v1/healthz" 2>/dev/null ||
    { printf 'nginx-container: the dokumenq site container did not come up\n' >&2; docker logs "${NAME_DQ}" >&2 || true; exit 1; }

# $1: curl args; echoes the upstream's xff=[...] body for any proxied path.
dq_xff() {
    curl -k -sS --max-time 5 "$@" "${dq_url}/v1/documents"
}

single_ip='^xff=\[[0-9]{1,3}(\.[0-9]{1,3}){3}\]$'
spoofed="$(dq_xff -H 'X-Forwarded-For: 6.6.6.6')"
plain="$(dq_xff)"

docker rm -f "${NAME_DQ}" >/dev/null 2>&1 || true

# Overwrite with the peer: exactly one dotted quad, nothing else.
if ! printf '%s' "${spoofed}" | grep -qE "${single_ip}"; then
    fail "a spoofed request did not reach the app as exactly one peer address (got: ${spoofed})"
fi
if printf '%s' "${spoofed}" | grep -q '6.6.6.6'; then
    fail "a client-supplied X-Forwarded-For survived the proxy — per-client keying is attacker-shapeable (got: ${spoofed})"
fi
# Without a client header the directive must still fire (removal regression:
# the upstream would echo an empty header).
if ! printf '%s' "${plain}" | grep -qE "${single_ip}"; then
    fail "without a client header the proxy did not set XFF to the peer — proxy_set_header drift (got: ${plain})"
fi

# --- the rumaq-v2 routing, upload cap, realip & header contract (vps #68, #767) -
cat >"${WORK}/site-rumaq-v2-upstream.conf" <<'CONF'
include /w/site-rumaq-v2.conf;
server {
    listen 127.0.0.1:8095;
    location / {
        add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header X-Frame-Options "DENY" always;
        default_type text/plain;
        return 200 "uri=$request_uri xff=[$http_x_forwarded_for] xri=[$http_x_real_ip] xfh=[$http_x_forwarded_host] xfp=[$http_x_forwarded_proto]";
    }
}
CONF
nginx_validator_conf /tmp/validate-rv2 /w/site-rumaq-v2-upstream.conf >"${WORK}/nginx-rv2.conf"

NAME_RV2="rumaq-v2-routes-$$"
docker rm -f "${NAME_RV2}" >/dev/null 2>&1 || true
docker run -d --name "${NAME_RV2}" --user 33:33 \
    -v "${WORK}:/w:ro" \
    -p 127.0.0.1::443 "${IMAGE}" \
    /bin/sh -c 'mkdir -p /tmp/validate-rv2 && exec /usr/sbin/nginx -c /w/nginx-rv2.conf -p /tmp/validate-rv2 -g "daemon off;"' >/dev/null ||
    fail "the rumaq-v2 site container did not start"

rv2_url="$(printf 'https://127.0.0.1:%s' "$(docker port "${NAME_RV2}" 443/tcp | head -1 | sed 's/.*://')")"
for _ in $(seq 1 50); do
    if curl -k -sS -o /dev/null --max-time 1 -H 'Host: rumaq.example.org' "${rv2_url}/healthz" 2>/dev/null; then
        break
    fi
    sleep 0.2
done
curl -k -sS -o /dev/null --max-time 1 -H 'Host: rumaq.example.org' "${rv2_url}/healthz" 2>/dev/null ||
    { printf 'nginx-container: the rumaq-v2 site container did not come up\n' >&2; docker logs "${NAME_RV2}" >&2 || true; exit 1; }

# 1. /internal/ is permanently sealed at 404, never reaches upstream, and emits nginx security headers.
internal_status="$(curl -k -sS -D "${WORK}/rv2-internal.headers" -o "${WORK}/rv2-internal.body" -w '%{http_code}' --max-time 5 \
    -H 'Host: rumaq.example.org' "${rv2_url}/internal/v1/runs")"
if [ "${internal_status}" != "404" ] || grep -q 'xff=\[' "${WORK}/rv2-internal.body"; then
    docker rm -f "${NAME_RV2}" >/dev/null 2>&1 || true
    fail "rumaq-v2 /internal/ was not sealed at 404 (status: ${internal_status})"
fi
for hdr in strict-transport-security x-content-type-options x-frame-options cache-control; do
    grep -qi "^${hdr}:" "${WORK}/rv2-internal.headers" || {
        docker rm -f "${NAME_RV2}" >/dev/null 2>&1 || true
        fail "rumaq-v2 /internal/ 404 is missing ${hdr}"
    }
done

# 2. Proxied routes overwrite XFF and X-Real-IP with $remote_addr, reject spoofed
#    CF-Connecting-IP from non-Cloudflare peers, and do NOT duplicate Hono security headers.
rv2_headers_ok='^uri=.* xff=\[[0-9]{1,3}(\.[0-9]{1,3}){3}\] xri=\[[0-9]{1,3}(\.[0-9]{1,3}){3}\] xfh=\[rumaq\.example\.org\] xfp=\[https\]$'
for path in /api/admin/review/queues /api/v1/offers /admin/review /account/me; do
    resp="$(curl -k -sS -D "${WORK}/rv2-proxy.headers" --max-time 5 -H 'Host: rumaq.example.org' \
        -H 'CF-Connecting-IP: 6.6.6.6' \
        -H 'X-Forwarded-For: 6.6.6.6' "${rv2_url}${path}")"
    if ! printf '%s' "${resp}" | grep -qE "${rv2_headers_ok}" || printf '%s' "${resp}" | grep -q '6.6.6.6'; then
        docker rm -f "${NAME_RV2}" >/dev/null 2>&1 || true
        fail "rumaq-v2 ${path} forwarded unexpected headers (got: ${resp})"
    fi
    for hdr in strict-transport-security x-content-type-options x-frame-options; do
        cnt="$(grep -ic "^${hdr}:" "${WORK}/rv2-proxy.headers" || true)"
        if [ "${cnt}" -ne 1 ]; then
            docker rm -f "${NAME_RV2}" >/dev/null 2>&1 || true
            fail "rumaq-v2 ${path} emitted ${cnt} ${hdr} headers (expected 1 from upstream without nginx duplication)"
        fi
    done
done

# 3. /api/admin/ allows 100 KiB upload (>64k server cap, <6m admin cap), while /api/v1/ rejects it (413).
head -c 102400 /dev/zero | tr '\0' 'a' >"${WORK}/rv2-100k.bin"
admin_upload_status="$(curl -k -sS -o /dev/null -w '%{http_code}' --max-time 5 \
    -H 'Host: rumaq.example.org' --data-binary @"${WORK}/rv2-100k.bin" \
    "${rv2_url}/api/admin/products/1/image")"
v1_upload_status="$(curl -k -sS -o /dev/null -w '%{http_code}' --max-time 5 \
    -H 'Host: rumaq.example.org' --data-binary @"${WORK}/rv2-100k.bin" \
    "${rv2_url}/api/v1/offers")"
docker rm -f "${NAME_RV2}" >/dev/null 2>&1 || true

[ "${admin_upload_status}" = "200" ] ||
    fail "rumaq-v2 /api/admin/ rejected a 100 KiB upload (status ${admin_upload_status}, expected 200 under 6m cap)"
[ "${v1_upload_status}" = "413" ] ||
    fail "rumaq-v2 /api/v1/ allowed a 100 KiB body past the 64k server cap (status ${v1_upload_status}, expected 413)"

printf 'nginx-container: OK\n'
