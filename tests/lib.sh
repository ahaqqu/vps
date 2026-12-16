#!/usr/bin/env bash
# tests/lib.sh — shared harness for the applier's tests. Sourced by every
# *.test.sh; never run directly.
#
# The tests drive bin/apply against a throwaway fixture root and a throwaway
# git checkout with a local bare origin. The host's own nginx, systemd-analyze,
# logrotate, visudo, shellcheck, postgres, pg_lsclusters, pg_config and getent
# are replaced by stubs on PATH, so the tests assert what the applier does with
# a validator's verdict without depending on the tools being installed. CI runs
# the real tools against the real configs in a second job.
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
# so a test can isolate exactly one validator. `postgres --describe-config`
# prints the parameter list the shipped posture uses: a test that adds a key the
# list does not carry proves the validator refuses an unknown setting. `getent`
# answers from the fixture account database written alongside it, so a `su`
# directive resolves against the fixture's accounts rather than the runner's.
make_stubs() {
    STUB_DIR="${SANDBOX}/stubs"
    mkdir -p "${STUB_DIR}"
    cat >"${STUB_DIR}/stub" <<'STUB'
#!/bin/sh
name=$(basename "$0")
echo "${name} $*" >>"${STUB_LOG:-/dev/null}"
case "${name}" in
    nginx)
        if [ "${STUB_ECHO_INCLUDED:-0}" = "1" ]; then
            inc=$(sed -n 's/^[[:space:]]*include[[:space:]]*//p' "$2" 2>/dev/null | head -1)
            [ -n "$inc" ] && cat "$inc"
        fi
        key=STUB_FAIL_NGINX
        ;;
    systemd-analyze) key=STUB_FAIL_SYSTEMD ;;
    logrotate)
        # What the validator handed the parser. A config with su directives is
        # read from a copy that has them commented out, so a test records the
        # file and asserts logrotate never saw the artifact itself.
        if [ -n "${STUB_LOGROTATE_SEEN:-}" ] && [ -f "${2:-}" ]; then
            cp "${2}" "${STUB_LOGROTATE_SEEN}/$(basename "${2}")"
        fi
        key=STUB_FAIL_LOGROTATE
        ;;
    getent)
        # The fixture host's accounts (see make_stubs): an account the database
        # does not carry is one the fixture box does not have. An all-digit
        # argument is an id, which getent resolves the way logrotate does.
        db="${STUB_NSS_DIR:-}/$1"
        [ -f "$db" ] || exit 2
        if [ -z "${2:-}" ]; then
            cat "$db"
            exit 0
        fi
        entry="$(awk -F: -v want="$2" '$1 == want || (want ~ /^[0-9]+$/ && $3 == want) { print; exit }' "$db")"
        [ -n "$entry" ] || exit 2
        printf '%s\n' "$entry"
        exit 0
        ;;
    visudo) key=STUB_FAIL_VISUDO ;;
    shellcheck) key=STUB_FAIL_SHELLCHECK ;;
    postgres)
        if [ "${STUB_FAIL_POSTGRES:-0}" = "1" ]; then
            echo "postgres: injected failure" >&2
            exit 1
        fi
        if [ "${1:-}" = "--describe-config" ]; then
            printf '%s\n' \
                listen_addresses log_destination logging_collector log_directory \
                log_filename log_rotation_age log_rotation_size log_truncate_on_rotation \
                log_line_prefix log_connections log_disconnections log_statement \
                log_min_duration_statement shared_buffers max_connections
            exit 0
        fi
        exit 0
        ;;
    pg_lsclusters) printf '%s\n' "${PG_LSCLUSTERS_OUTPUT:-}" ; exit 0 ;;
    pg_config)
        case "${1:-}" in
            --version) printf '%s\n' "${PG_CONFIG_VERSION_OUTPUT:-}" ;;
            *) exit 0 ;;
        esac
        ;;
    gh)
        case "${STUB_GH_PROTECTION:-}" in
            enforced)
                echo '{"required_status_checks":{}}'
                exit 0
                ;;
            absent)
                echo "gh: Not Found (HTTP 404)" >&2
                exit 1
                ;;
            *)
                echo "gh: HTTP 403: Resource not accessible by integration" >&2
                exit 1
                ;;
        esac
        ;;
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
    # The fixture host's account database, which the getent stub answers from.
    # The logrotate validator resolves every `su` user and group there, and the
    # shipped Postgres stanza names the postgres account a CI runner does not
    # have: the fixture owns the answer, so the check runs without depending on
    # the machine running the suite.
    STUB_NSS_DIR="${SANDBOX}/nss"
    mkdir -p "${STUB_NSS_DIR}"
    cat >"${STUB_NSS_DIR}/passwd" <<'NSS'
root:x:0:0:root:/root:/bin/bash
postgres:x:999:999:PostgreSQL administrator:/var/lib/postgresql:/bin/bash
syslog:x:102:106::/home/syslog:/usr/sbin/nologin
www-data:x:33:33:www-data:/var/www:/usr/sbin/nologin
NSS
    cat >"${STUB_NSS_DIR}/group" <<'NSS'
root:x:0:
postgres:x:999:
adm:x:4:syslog
syslog:x:106:
www-data:x:33:
NSS
    export STUB_NSS_DIR
    local tool
    for tool in nginx systemd-analyze logrotate visudo shellcheck postgres pg_lsclusters pg_config gh getent; do
        ln -sf stub "${STUB_DIR}/${tool}"
    done
    export PATH="${STUB_DIR}:${PATH}"
}

# make_fake_systemctl — a systemctl that tracks enable/active state in a
# directory, so the applier's service actions are exercised rather than logged.
# SYSTEMCTL_FAIL_MATCH fails any invocation whose argument line contains it.
make_fake_systemctl() {
    SYSTEMCTL_STATE_DIR="${SANDBOX}/systemctl-state"
    mkdir -p "${SYSTEMCTL_STATE_DIR}"
    cat >"${STUB_DIR}/systemctl" <<'STUB'
#!/bin/sh
echo "systemctl $*" >>"${STUB_LOG:-/dev/null}"
state="${SYSTEMCTL_STATE_DIR:?}"
mkdir -p "$state"
if [ -n "${SYSTEMCTL_FAIL_MATCH:-}" ]; then
    case "$*" in
        *"${SYSTEMCTL_FAIL_MATCH}"*)
            echo "systemctl: injected failure: $*" >&2
            exit 1
            ;;
    esac
fi
cmd="$1"
shift
case "$cmd" in
    is-enabled)
        if [ -f "$state/$1.enabled" ]; then echo enabled; exit 0; else echo disabled; exit 1; fi
        ;;
    is-active)
        if [ -f "$state/$1.active" ]; then echo active; exit 0; else echo inactive; exit 1; fi
        ;;
    enable)
        if [ "${1:-}" = "--now" ]; then
            shift
            set_now=1
        else
            set_now=0
        fi
        unit="$1"
        # Live systemctl refuses to enable a unit whose file is not installed.
        # A fixture that sets this catches a rollback re-enabling before the
        # removal restored the unit file.
        if [ "${SYSTEMCTL_REQUIRE_UNIT_FILE:-0}" = "1" ] && [ ! -f "${SYSTEMCTL_UNIT_DIR:-}/$unit" ]; then
            echo "systemctl: unit file $unit not found" >&2
            exit 1
        fi
        : >"$state/$unit.enabled"
        if [ "$set_now" = "1" ]; then : >"$state/$unit.active"; fi
        exit 0
        ;;
    disable)
        if [ "${1:-}" = "--now" ]; then
            shift
            rm -f "$state/$1.active"
        fi
        rm -f "$state/$1.enabled"
        exit 0
        ;;
    start) : >"$state/$1.active"; exit 0 ;;
    stop) rm -f "$state/$1.active"; exit 0 ;;
    daemon-reload | reload | restart) exit 0 ;;
    reset-failed) exit 0 ;;
    show) echo "${SYSTEMCTL_RESULT:-success}"; exit 0 ;;
    *) exit 0 ;;
esac
STUB
    chmod +x "${STUB_DIR}/systemctl"
    export SYSTEMCTL_STATE_DIR
    export VPS_SYSTEMCTL="${STUB_DIR}/systemctl"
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
        "${ROOT}/etc/homepage" \
        "${ROOT}/etc/gunbatte" \
        "${ROOT}/etc/rumaq" \
        "${ROOT}/etc/autq" \
        "${ROOT}/etc/autq-staging" \
        "${ROOT}/etc/vps/deploy" \
        "${ROOT}/srv/homepage" \
        "${ROOT}/srv/gunbatte/website" \
        "${ROOT}/srv/rumaq-scraper/browsers" \
        "${ROOT}/srv/vps-incoming" \
        "${ROOT}/srv/vps-staging" \
        "${ROOT}/srv/gunbatte.vps-staging" \
        "${ROOT}/srv/autq.app" \
        "${ROOT}/srv/autq.app.vps-staging" \
        "${ROOT}/srv/autq-staging.app" \
        "${ROOT}/srv/autq-staging.app.vps-staging" \
        "${ROOT}/srv/vps-ops" \
        "${ROOT}/home/kajianq-deploy/gunbatte" \
        "${ROOT}/var/lib/kajianq" \
        "${ROOT}/var/lib/rumaq-scraper" \
        "${ROOT}/var/lib/autq" \
        "${ROOT}/var/lib/autq-staging" \
        "${ROOT}/certs"
    # The applier re-parses the installed sudoers tree after a grant change;
    # the fixture needs the root file visudo -cf reads (its stubbed tool only
    # records the invocation, the container gate runs the real one).
    printf '# fixture sudoers; includedir is the box configuration\n' >"${ROOT}/etc/sudoers"
    printf 'fixture certificate\n' >"${ROOT}/certs/fullchain.pem"
    printf 'fixture key\n' >"${ROOT}/certs/privkey.pem"
    # A bootstrapped box records the branch-protection decision before the first
    # apply, because the vps manifest arms vps-apply.timer. Tests that do not
    # exercise C1 start from that state.
    printf 'state=enforced\nsource=fixture\n' >"${ROOT}/var/lib/vps/protection"
    chmod 600 "${ROOT}/var/lib/vps/protection"
}

# make_env — the root-only env files the applier sources. Mode 0600 with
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

    cat >"${ROOT}/etc/homepage/proxy.env" <<EOF
HOMEPAGE_DOMAIN=homepage.fixture.example.org
EOF
    chmod 600 "${ROOT}/etc/homepage/proxy.env"

    cat >"${ROOT}/etc/gunbatte/proxy.env" <<EOF
GUNBATTE_GAME_HOST=play.gunbatte.fixture.example.org
GUNBATTE_SITE_HOST=gunbatte.fixture.example.org
GUNBATTE_WEB_ROOT=${ROOT}/srv/gunbatte/website
GUNBATTE_PORT=8321
GUNBATTE_DIR=${ROOT}/home/kajianq-deploy/gunbatte
GUNBATTE_USER=kajianq-deploy
GUNBATTE_STAGING=${ROOT}/srv/gunbatte.vps-staging
EOF
    chmod 600 "${ROOT}/etc/gunbatte/proxy.env"

    cat >"${ROOT}/etc/rumaq/scraper.env" <<EOF
OPEN_ROUTER_KEY=fixture
RUMAQ_INGEST_URL=https://rumaq.fixture.example.org/api/internal/ingest/prices
RUMAQ_INGEST_SECRET=fixture
RUMAQ_PUBLISH=true
EOF
    chmod 600 "${ROOT}/etc/rumaq/scraper.env"

    # The RumaQ v2 env files, gated by the activation's env rows (vps #56):
    # each unit reads exactly its own file, and the requires row checks both
    # database URLs across the merged set. The config dir comes from the
    # sitting at 0750, the posture the manifest's dir row declares.
    install -d -m 750 "${ROOT}/etc/rumaq-app"
    cat >"${ROOT}/etc/rumaq-app/web-api.env" <<EOF
RUMAQ_DATABASE_URL=postgres://rumaq_app@127.0.0.1:5432/rumaq
RUMAQ_PORT=8095
RUMAQ_LOG_LEVEL=info
EOF
    printf 'RUMAQ_LOG_LEVEL=info\n' >"${ROOT}/etc/rumaq-app/worker.env"
    printf 'RUMAQ_MIGRATOR_DATABASE_URL=postgres://rumaq_migrator@127.0.0.1:5432/rumaq\n' \
        >"${ROOT}/etc/rumaq-app/migrate.env"
    # The v2 site's render env (vps #55, V3; cutover #767): the hostname and TLS
    # paths the applier substitutes into rumaq-v2.conf; the stub nginx never
    # reads them and the real one only needs the files present.
    cat >"${ROOT}/etc/rumaq-app/site.env" <<EOF
RUMAQ_DOMAIN=rumaq.fixture.example.org
RUMAQ_TLS_CERT=${ROOT}/certs/fullchain.pem
RUMAQ_TLS_KEY=${ROOT}/certs/privkey.pem
EOF
    chmod 600 "${ROOT}"/etc/rumaq-app/*.env

    cat >"${ROOT}/etc/autq/autq.env" <<EOF
AUTQ_PUBLIC_URL=https://autq.fixture.example.org
AUTQ_TLS_CERT=${ROOT}/certs/fullchain.pem
AUTQ_TLS_KEY=${ROOT}/certs/privkey.pem
AUTQ_GOOGLE_CLIENT_ID=fixture-google-client-id
EOF
    chmod 600 "${ROOT}/etc/autq/autq.env"

    cat >"${ROOT}/etc/autq-staging/autq-staging.env" <<EOF
AUTQ_PUBLIC_URL=https://autq-staging.fixture.example.org
AUTQ_STAGING_TLS_CERT=${ROOT}/certs/fullchain.pem
AUTQ_STAGING_TLS_KEY=${ROOT}/certs/privkey.pem
AUTQ_GOOGLE_CLIENT_ID=fixture-staging-client-id
EOF
    chmod 600 "${ROOT}/etc/autq-staging/autq-staging.env"
}

# make_repo — a working copy of this repository with a local bare origin, on
# main and clean. Every test that runs a guarded mode starts here. Every project
# directory is copied: the applier reads every tracked `*/manifest` at the
# verified commit, so a fixture with only KajianQ would test a different set
# from the one the repository installs.
make_repo() {
    REPO="${SANDBOX}/repo"
    ORIGIN="${SANDBOX}/origin.git"
    mkdir -p "${REPO}"
    cp -a "${REPO_UNDER_TEST}/bin" "${REPO_UNDER_TEST}/kajianq" \
        "${REPO_UNDER_TEST}/homepage" "${REPO_UNDER_TEST}/gunbatte" \
        "${REPO_UNDER_TEST}/rumaq" "${REPO_UNDER_TEST}/autq" \
        "${REPO_UNDER_TEST}/autq-staging" "${REPO_UNDER_TEST}/ops" \
        "${REPO_UNDER_TEST}/host" "${REPO_UNDER_TEST}/vps" "${REPO}/"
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
