#!/usr/bin/env bash
# tests/lib.sh — shared harness for the applier's tests. Sourced by every
# *.test.sh; never run directly.
#
# The tests drive bin/apply against a throwaway fixture root and a throwaway
# git checkout with a local bare origin. The host's own nginx, systemd-analyze,
# logrotate, visudo and shellcheck are replaced by stubs on PATH, so the tests
# assert what the applier does with a validator's verdict without depending on
# the tools being installed. CI runs the real tools against the real configs in
# a second job.
#
# Assertions never abort the file: every failed expectation is reported and the
# file's exit status is nonzero at the end, so one run shows the whole picture.

# shellcheck shell=bash

REPO_UNDER_TEST="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAILS=0
CHECKS=0

ok() {
    CHECKS=$((CHECKS + 1))
}

bad() {
    CHECKS=$((CHECKS + 1))
    FAILS=$((FAILS + 1))
    printf 'FAIL: %s\n' "$*" >&2
}

assert_eq() {
    local actual="$1" expected="$2" what="${3:-value}"
    if [ "${actual}" = "${expected}" ]; then ok; else bad "${what}: expected [${expected}], got [${actual}]"; fi
}

assert_ne() {
    local actual="$1" unexpected="$2" what="${3:-value}"
    if [ "${actual}" != "${unexpected}" ]; then ok; else bad "${what}: did not expect [${unexpected}]"; fi
}

assert_contains() {
    local haystack="$1" needle="$2" what="${3:-output}"
    case "${haystack}" in
        *"${needle}"*) ok ;;
        *) bad "${what}: missing [${needle}] in output:\n${haystack}" ;;
    esac
}

assert_not_contains() {
    local haystack="$1" needle="$2" what="${3:-output}"
    case "${haystack}" in
        *"${needle}"*) bad "${what}: unexpectedly found [${needle}]" ;;
        *) ok ;;
    esac
}

assert_file_eq() {
    local actual="$1" expected="$2" what="${3:-file}"
    if cmp -s "${actual}" "${expected}"; then ok; else bad "${what}: ${actual} differs from ${expected}"; fi
}

assert_file_exists() {
    if [ -f "$1" ]; then ok; else bad "missing file: $1"; fi
}

assert_no_file() {
    if [ -e "$1" ]; then bad "unexpected path exists: $1"; else ok; fi
}

assert_status() {
    local expected="$1" what="$2"
    if [ "${LAST_STATUS}" -eq "${expected}" ]; then ok; else bad "${what}: expected exit ${expected}, got ${LAST_STATUS} (log: ${LOG})"; fi
}

assert_link_to() {
    local path="$1" target="$2"
    if [ -L "${path}" ] && [ "$(readlink "${path}")" = "${target}" ]; then
        ok
    else
        bad "${path}: expected symlink to ${target}, got [$(readlink "${path}" 2>/dev/null || echo missing)]"
    fi
}

finish() {
    if [ "${FAILS}" -ne 0 ]; then
        printf 'FAILED %s (%d/%d checks failed)\n' "$(basename "$0")" "${FAILS}" "${CHECKS}"
        exit 1
    fi
    printf 'OK %s (%d checks)\n' "$(basename "$0")" "${CHECKS}"
}

new_sandbox() {
    SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/vps-test.XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '${SANDBOX}'" EXIT
    STUB_LOG="${SANDBOX}/stub.log"
    LOG="${SANDBOX}/apply.log"
    export STUB_LOG
}

# make_stubs — a PATH directory whose tools record their invocation and fail on
# demand. STUB_FAIL_<TOOL>=1 makes that tool exit 1; everything else succeeds,
# so a test can isolate exactly one validator.
make_stubs() {
    STUB_DIR="${SANDBOX}/stubs"
    mkdir -p "${STUB_DIR}"
    cat >"${STUB_DIR}/stub" <<'STUB'
#!/bin/sh
name=$(basename "$0")
echo "${name} $*" >>"${STUB_LOG:-/dev/null}"
case "${name}" in
    nginx) key=STUB_FAIL_NGINX ;;
    systemd-analyze) key=STUB_FAIL_SYSTEMD ;;
    logrotate) key=STUB_FAIL_LOGROTATE ;;
    visudo) key=STUB_FAIL_VISUDO ;;
    shellcheck) key=STUB_FAIL_SHELLCHECK ;;
    *) key=STUB_FAIL_NONE ;;
esac
eval "fail=\${${key}:-0}"
if [ "${fail}" = "1" ]; then
    echo "${name}: injected failure" >&2
    exit 1
fi
exit 0
STUB
    chmod +x "${STUB_DIR}/stub"
    local tool
    for tool in nginx systemd-analyze logrotate visudo shellcheck; do
        ln -sf stub "${STUB_DIR}/${tool}"
    done
    export PATH="${STUB_DIR}:${PATH}"
}

# make_root — the fixture tree the applier installs into. It mirrors the
# directories the real destinations need, plus dummy certificate files the
# render can name.
make_root() {
    ROOT="${SANDBOX}/root"
    mkdir -p \
        "${ROOT}/etc/nginx/sites-available" \
        "${ROOT}/etc/nginx/sites-enabled" \
        "${ROOT}/etc/systemd/system" \
        "${ROOT}/etc/systemd/journald.conf.d" \
        "${ROOT}/etc/logrotate.d" \
        "${ROOT}/etc/sudoers.d" \
        "${ROOT}/etc/postgresql/16/main/conf.d" \
        "${ROOT}/usr/local/sbin" \
        "${ROOT}/var/lib/vps" \
        "${ROOT}/etc/kajianq" \
        "${ROOT}/certs"
    printf 'fixture certificate\n' >"${ROOT}/certs/fullchain.pem"
    printf 'fixture key\n' >"${ROOT}/certs/privkey.pem"
}

# make_env — the root-only render env file the applier sources. Mode 0600 with
# values that identify the fixture, so a test can prove a value never reached
# the log.
make_env() {
    cat >"${ROOT}/etc/kajianq/proxy.env" <<EOF
KAJIANQ_DOMAIN=fixture-secret-host.example.org
KAJIANQ_TLS_CERT=${ROOT}/certs/fullchain.pem
KAJIANQ_TLS_KEY=${ROOT}/certs/privkey.pem
KAJIANQ_API_UPSTREAM=http://127.0.0.1:8787
EOF
    chmod 600 "${ROOT}/etc/kajianq/proxy.env"
}

# make_repo — a working copy of this repository with a local bare origin, on
# main and clean. Every test that runs a guarded mode starts here.
make_repo() {
    REPO="${SANDBOX}/repo"
    ORIGIN="${SANDBOX}/origin.git"
    mkdir -p "${REPO}"
    cp -a "${REPO_UNDER_TEST}/bin" "${REPO_UNDER_TEST}/kajianq" \
        "${REPO_UNDER_TEST}/host" "${REPO_UNDER_TEST}/systemd" "${REPO}/"
    git -C "${REPO}" init -q -b main
    git -C "${REPO}" add -A
    git -C "${REPO}" -c user.name=test -c user.email=test@example.org commit -qm "fixture: initial"
    git init -q --bare "${ORIGIN}"
    # A bare repository's HEAD defaults to master; point it at the branch the
    # fixture pushes so a clone of it is not empty.
    git -C "${ORIGIN}" symbolic-ref HEAD refs/heads/main
    git -C "${REPO}" remote add origin "${ORIGIN}"
    git -C "${REPO}" push -q origin main
}

# commit_repo <message> — commit everything currently staged/unstaged and push
# it to the fixture origin, the way a merged change would arrive.
commit_repo() {
    git -C "${REPO}" add -A
    git -C "${REPO}" -c user.name=test -c user.email=test@example.org commit -qm "${1:-fixture: change}"
    git -C "${REPO}" push -q origin main
}

# clone_other — a second checkout of the fixture origin, for pushing a commit
# the applier's checkout has not seen.
clone_other() {
    OTHER="${SANDBOX}/other"
    git clone -q "${ORIGIN}" "${OTHER}"
}

# run_apply [args...] — run the applier from the fixture checkout into the
# fixture root, capture combined output in $LOG and the status in $LAST_STATUS.
run_apply() {
    LAST_STATUS=0
    (cd "${REPO}" && "${REPO}/bin/apply" --repo "${REPO}" --root "${ROOT}" "$@") >"${LOG}" 2>&1 || LAST_STATUS=$?
    # shellcheck disable=SC2034  # read by the sourcing test file
    LAST_OUTPUT="$(cat "${LOG}")"
}

# run_tool <path> [args...] — run a repo script directly (secrets, plan).
run_tool() {
    LAST_STATUS=0
    local tool="$1"
    shift
    "${tool}" "$@" >"${LOG}" 2>&1 || LAST_STATUS=$?
    # shellcheck disable=SC2034  # read by the sourcing test file
    LAST_OUTPUT="$(cat "${LOG}")"
}
