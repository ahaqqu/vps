#!/bin/sh
# autq/probe/autq-probe.sh — the hourly synthetic probe of PRODUCTION
# (AutQ §5, Rev 2 monitoring addition). Detects an identity outage BETWEEN
# deploys, which a deploy-time smoke cannot. Installed by the vps applier at
# /usr/local/sbin/autq-probe; scheduled by autq-probe.timer. No login is
# performed — cookie-free, no secrets, no state written:
#   1. discovery reachable + issuer pinned + RS256 advertised
#   2. JWKS served with a kid
#   3. an unauthenticated /authorize bounce carries the continue target
#
# The fixture pair must be a REGISTERED (client, redirect) pair — AutQ's
# exact redirect match (§4.9 item 2) allows no wildcards, and an unregistered
# client 400s before any bounce (found live: an earlier draft probed
# client_id=probe and failed 400 on the real server). The fixture values also
# satisfy the authorize validation floor (state ≥ 16 chars, a real S256
# challenge). smoke-probe's registered literal redirect is a nonexistent
# host on purpose: the unauthenticated bounce never redirects there.
#
# Alerting is the failed unit + journal (ops/doctor.sh flags failed units);
# a dedicated alert destination is still an open follow-up.
#
# This is the installed copy of AutQ scripts/smoke/probe.sh; keep the two
# in step.

set -eu

BASE_URL=${AUTQ_PROBE_BASE_URL:-https://autq.ahaqqu.com}
CLIENT_ID=${AUTQ_PROBE_CLIENT_ID:-smoke-probe}
STATE=probe-state-00000001
NONCE=probe-nonce-000000001
# The challenge is a real S256 commitment (43 unpadded base64url chars of a
# SHA-256 digest) — the verifier never travels, so a fixed one is safe.
VERIFIER=probe-verifier-0000000000000000000000000000000000000000
CHALLENGE=$(printf '%s' "${VERIFIER}" | openssl dgst -sha256 -binary | openssl base64 -A | tr '+/' '-_' | tr -d '=')
# The registered literal, percent-encoded for the query string:
# https://probe.invalid/cb
REDIRECT_ENC=https%3A%2F%2Fprobe.invalid%2Fcb

fail() {
    echo "PROBE FAIL: $1" >&2
    exit 1
}

discovery=$(curl -fsS --max-time 10 "${BASE_URL}/.well-known/openid-configuration") \
    || fail "discovery unreachable"
printf '%s\n' "${discovery}" | grep -q "\"issuer\":\"${BASE_URL}\"" || fail "issuer mismatch"
printf '%s\n' "${discovery}" | grep -q '"RS256"' || fail "RS256 not advertised"

jwks=$(curl -fsS --max-time 10 "${BASE_URL}/.well-known/jwks.json") || fail "jwks unreachable"
printf '%s\n' "${jwks}" | grep -q '"kid"' || fail "jwks has no kid"

authorize_redirect=$(curl -fsS --max-time 10 -o /dev/null -w '%{redirect_url}' \
    "${BASE_URL}/authorize?response_type=code&client_id=${CLIENT_ID}&redirect_uri=${REDIRECT_ENC}&scope=openid&state=${STATE}&nonce=${NONCE}&code_challenge=${CHALLENGE}&code_challenge_method=S256") \
    || fail "authorize unreachable"
printf '%s\n' "${authorize_redirect}" | grep -q "continue=%2Fauthorize" \
    || fail "authorize did not bounce to /login with the request: ${authorize_redirect}"

echo "PROBE OK $(date -Iseconds) ${BASE_URL}"
