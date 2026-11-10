#!/usr/bin/env bash
# tests/vps-deploy.test.sh
#
# Invariant under test: the only privileged deploy path does exactly one thing —
# verify a root-installed config and a deploy-identity-owned artifact, swap the
# configured tree, restart, health-check, and undo the swap when anything after
# the rename fails. It never trusts a path from an argument, never extracts an
# entry that could escape the staging tree, never reads a config that is not
# root-installed, and never touches /etc.
#
# The helper is sourced with VPS_DEPLOY_FIXTURE=1 (the same switch the applier's
# own suite cannot use); the executed entry point hardcodes the real config
# directory, lock directory and root requirement. Fake systemctl/curl/rsync/logger
# record what the helper did, so the assertions are about behaviour, not logs.

# shellcheck disable=SC2030,SC2031  # the subshell is the isolation boundary; parent state is not mutated
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
HELPER="${REPO_UNDER_TEST}/vps/bin/vps-deploy"
FAKEBIN="${SANDBOX}/fakebin"
FAKE_DIR="${SANDBOX}/flags"
FAKE_STATE="${SANDBOX}/systemctl-state"
FAKE_LOG="${SANDBOX}/commands.log"
ETC="${SANDBOX}/etc/vps/deploy"
LOCK="${SANDBOX}/lock"
TARGET="${SANDBOX}/srv/demo"
STAGING="${SANDBOX}/srv/demo.vps-staging"
STATE="${SANDBOX}/state"
PUBLISH="${SANDBOX}/www"
ARTIFACT="${SANDBOX}/incoming/demo.tar.gz"

mkdir -p "${FAKEBIN}" "${FAKE_DIR}" "${FAKE_STATE}" "${ETC}" "${LOCK}" "${STAGING}" \
    "${SANDBOX}/srv" "${SANDBOX}/incoming" "${PUBLISH}" "${STATE}"
chmod 700 "${STAGING}"

make_fakes() {
    cat >"${FAKEBIN}/systemctl" <<'STUB'
#!/bin/sh
echo "systemctl $*" >>"${FAKE_LOG:-/dev/null}"
[ -e "${FAKE_DIR:?}/systemctl-fail" ] && { echo "systemctl: injected failure" >&2; exit 1; }
cmd="$1"
shift
case "$cmd" in
    restart | start)
        unit="$1"
        [ -e "${FAKE_DIR:?}/systemctl-no-activate" ] || touch "${FAKE_STATE:?}/${unit}.active"
        ;;
    stop)
        unit="$1"
        rm -f "${FAKE_STATE:?}/${unit}.active"
        ;;
    is-active)
        quiet=0
        if [ "${1:-}" = "--quiet" ]; then
            quiet=1
            shift
        fi
        if [ -f "${FAKE_STATE:?}/${1}.active" ]; then
            [ "${quiet}" -eq 1 ] || echo active
            exit 0
        fi
        [ "${quiet}" -eq 1 ] || echo inactive
        exit 1
        ;;
    show)
        unit=""
        for arg in "$@"; do
            case "${arg}" in
                -p | ActiveState,SubState) ;;
                *) unit="${arg}" ;;
            esac
        done
        [ -n "${unit}" ] || exit 2
        if [ -f "${FAKE_STATE:?}/${unit}.active" ]; then
            printf 'ActiveState=active\nSubState=running\n'
        else
            printf 'ActiveState=inactive\nSubState=dead\n'
        fi
        ;;
esac
exit 0
STUB
    cat >"${FAKEBIN}/curl" <<'STUB'
#!/bin/sh
echo "curl $*" >>"${FAKE_LOG:-/dev/null}"
[ -e "${FAKE_DIR:?}/curl-fail" ] && exit 7
exit 0
STUB
    cat >"${FAKEBIN}/rsync" <<'STUB'
#!/bin/sh
echo "rsync $*" >>"${FAKE_LOG:-/dev/null}"
[ -e "${FAKE_DIR:?}/rsync-fail" ] && { echo "rsync: injected failure" >&2; exit 1; }
src="" dst=""
for arg in "$@"; do
    case "$arg" in
        -*) ;;
        *)
            if [ -z "$src" ]; then src="$arg"; else dst="$arg"; fi
            ;;
    esac
done
[ -n "$src" ] && [ -n "$dst" ] || exit 2
mkdir -p "$dst"
cp -a "$src." "$dst/" 2>/dev/null || cp -a "$src"/* "$dst"/
STUB
    cat >"${FAKEBIN}/logger" <<'STUB'
#!/bin/sh
echo "logger $*" >>"${FAKE_LOG:-/dev/null}"
exit 0
STUB
    cat >"${FAKEBIN}/sleep" <<'STUB'
#!/bin/sh
exit 0
STUB
    chmod +x "${FAKEBIN}"/*
}

write_config() {
    local upload_user="${1:-$(id -un)}" max_bytes="${2:-1048576}" kind="${3:-service}" max_unpacked_bytes="${4:-1048576}"
    local units="${5-demo.service}" preserve="${6-ladder.db replays}"
    cat >"${ETC}/demo.conf" <<EOF
app=demo
kind=${kind}
service_user=$(id -un)
target_dir=${TARGET}
staging_dir=${STAGING}
artifact=${ARTIFACT}
upload_user=${upload_user}
units=${units}
health_url=http://127.0.0.1:9/health
health_retries=1
preserve=${preserve}
publish=website:${PUBLISH}
target_owner=$(id -un)
target_group=$(id -gn)
target_mode=755
max_bytes=${max_bytes}
max_unpacked_bytes=${max_unpacked_bytes:-1048576}
EOF
    chmod 600 "${ETC}/demo.conf"
}

build_artifact() {
    local version="$1"
    local build="${SANDBOX}/build"
    rm -rf "${build}"
    mkdir -p "${build}/website"
    printf '%s\n' "${version}" >"${build}/index.html"
    chmod 666 "${build}/index.html"
    printf 'site-%s\n' "${version}" >"${build}/website/index.html"
    tar -czf "${ARTIFACT}" -C "${build}" .
}

run_helper() {
    local app="$1" mode="${2:-deploy}"
    LAST_STATUS=0
    (
        export PATH="${FAKEBIN}:${PATH}"
        export VPS_DEPLOY_FIXTURE=1
        export VPS_DEPLOY_ETC_DIR="${ETC}"
        export VPS_DEPLOY_LOCK_DIR="${LOCK}"
        export FAKE_DIR FAKE_STATE FAKE_LOG
        # VPS_TREE_CHOWN is the ownership recorder: the fixture cannot chown, so
        # the helper substitutes this command and a case asserts what it asked
        # for instead of what the filesystem says
        # (tests/vps-deploy-root.test.sh asserts the real owner as root).
        [ -z "${VPS_TREE_CHOWN:-}" ] || export VPS_TREE_CHOWN VPS_TREE_CHOWN_LOG
        # shellcheck source=vps/bin/vps-deploy
        . "${HELPER}"
        APP="${app}"
        MODE="${mode}"
        load_config
        if [ "${mode}" = "rollback" ]; then
            do_rollback
        else
            do_deploy
        fi
    ) >"${LOG}" 2>&1 || LAST_STATUS=$?
    LAST_OUTPUT="$(cat "${LOG}")"
}

# run_main [args...] — the real CLI parser plus dispatch, in the fixture so a
# parse refusal is asserted without a root shell or a real config root.
run_main() {
    LAST_STATUS=0
    (
        export PATH="${FAKEBIN}:${PATH}"
        export VPS_DEPLOY_FIXTURE=1
        export VPS_DEPLOY_ETC_DIR="${ETC}"
        export VPS_DEPLOY_LOCK_DIR="${LOCK}"
        export FAKE_DIR FAKE_STATE FAKE_LOG
        # shellcheck source=vps/bin/vps-deploy
        . "${HELPER}"
        main "$@"
    ) >"${LOG}" 2>&1 || LAST_STATUS=$?
    LAST_OUTPUT="$(cat "${LOG}")"
}

assert_state() {
    local expected="$1" what="$2"
    if [ -f "${TARGET}/index.html" ] && [ "$(cat "${TARGET}/index.html")" = "${expected}" ]; then
        ok
    else
        bad "${what}: expected ${TARGET}/index.html to hold [${expected}], got [$(cat "${TARGET}/index.html" 2>/dev/null || echo missing)]"
    fi
}

make_fakes
write_config
build_artifact v1

# --- 1. an app without a config is refused --------------------------------
run_helper nothere
assert_ne "${LAST_STATUS}" "0" "an unknown app is refused"
assert_contains "${LAST_OUTPUT}" "deploy config" "the refusal names the missing config"
assert_no_file "${TARGET}" "nothing was swapped"

# --- 2. a group/world-writable config is refused --------------------------
chmod 666 "${ETC}/demo.conf"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "a loose config is refused"
assert_contains "${LAST_OUTPUT}" "group/other must not be able to write" "the refusal names the mode"
assert_no_file "${TARGET}" "nothing was swapped"
chmod 600 "${ETC}/demo.conf"

# --- 2b. a target under /etc is refused before any write ------------------
write_config
sed -i 's|^target_dir=.*|target_dir=/etc/demo|' "${ETC}/demo.conf"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "a target under /etc is refused"
assert_contains "${LAST_OUTPUT}" "outside /etc" "the refusal names the unsafe path"
assert_no_file "${TARGET}" "nothing was swapped"
write_config

# --- 3. an artifact owned by another user is refused ----------------------
if [ "$(id -u)" -ne 0 ]; then
    write_config "root"
    run_helper demo
    assert_ne "${LAST_STATUS}" "0" "an artifact owned by another user is refused"
    assert_contains "${LAST_OUTPUT}" "not root" "the refusal names the upload owner"
    assert_no_file "${TARGET}" "nothing was swapped"
    write_config
else
    printf 'SKIP owner check (running as root)\n'
fi

# --- 4. an artifact entry that traverses upward is refused before extract --
cat >"${FAKEBIN}/tar" <<'STUB'
#!/bin/sh
case "$*" in
    *-tzf*) printf '../evil\n' ;;
    *-tvzf*) printf '%s\n' '-rw-r--r-- 0/0 1 2026-01-01 00:00 ../evil' ;;
    *) exit 2 ;;
esac
STUB
chmod +x "${FAKEBIN}/tar"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "a traversing artifact is refused"
assert_contains "${LAST_OUTPUT}" "traverses upward" "the refusal names the traversal"
assert_no_file "${TARGET}" "nothing was swapped"
rm -f "${FAKEBIN}/tar"

# --- 5. a symlink inside the artifact is refused --------------------------
build="${SANDBOX}/build"
printf 'safe\n' >"${build}/safe"
ln -s /etc/passwd "${build}/escape"
tar -czf "${ARTIFACT}" -C "${build}" .
rm -f "${build}/escape"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "an artifact with a symlink is refused"
assert_contains "${LAST_OUTPUT}" "non-regular entry" "the refusal names the symlink"
assert_no_file "${TARGET}" "nothing was swapped"

# --- 6. a first deploy swaps, restarts, publishes and journals -----------
build_artifact v1
: >"${FAKE_LOG}"
run_helper demo
assert_status 0 "a first deploy succeeds"
assert_state "v1" "the new tree is in place"
assert_no_file "${TARGET}.previous" "no previous tree exists on a first deploy"
assert_file_exists "${PUBLISH}/index.html" "the website tree was published"
assert_contains "$(cat "${PUBLISH}/index.html")" "site-v1" "the published bytes are the artifact's"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl restart demo.service" "the unit was restarted"
assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl stop" "a bare deploy does not stop a unit"
assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl start demo.service" \
    "a bare deploy does not gain the service-verb start path"
assert_contains "$(cat "${FAKE_LOG}")" "curl -fsS -m 5 http://127.0.0.1:9/health" "the health URL was checked"
assert_contains "$(cat "${FAKE_LOG}")" "logger -t vps-deploy" "the helper journaled through logger"
assert_contains "${LAST_OUTPUT}" "deployed demo" "the helper reported success"
assert_no_file "${STAGING}/demo.incoming" "the staging tree is removed"
assert_eq "$(stat -c '%a' "${TARGET}")" "755" "the deployed target has the contract's exact mode"

# --- 7. a second deploy keeps state and the previous tree -----------------
printf 'best score\n' >"${TARGET}/ladder.db"
mkdir -p "${TARGET}/replays"
printf 'replay\n' >"${TARGET}/replays/r1"
build_artifact v2
run_helper demo
assert_status 0 "a second deploy succeeds"
assert_state "v2" "the new tree is in place"
assert_contains "$(cat "${TARGET}/ladder.db")" "best score" "the preserved file survives the swap"
assert_contains "$(cat "${TARGET}/replays/r1")" "replay" "the preserved directory survives the swap"
assert_contains "$(cat "${TARGET}.previous/index.html")" "v1" "the previous tree holds the old version"
assert_no_file "${TARGET}.previous/ladder.db" "state moved into the new tree, not the previous slot"

# --- 8. --rollback restores the previous tree and keeps the undone tree --
# A legacy previous tree can carry 2775; rollback applies the contract's 755
# exactly, not coreutils' 3-digit form that preserves a directory's setgid.
chmod 2775 "${TARGET}.previous"
run_helper demo rollback
assert_status 0 "a rollback succeeds"
assert_state "v1" "the previous tree is back"
assert_eq "$(cat "${TARGET}/ladder.db")" "best score" "state survives the rollback"
assert_eq "$(stat -c '%a' "${TARGET}")" "755" "rollback clears a setgid bit from the restored target"
assert_file_exists "${TARGET}.failed/index.html" "the undone tree is kept for inspection"
assert_no_file "${TARGET}.previous" "the previous slot is consumed"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl restart demo.service" "the unit was restarted after rollback"

# --- 9. a failed health check undoes the swap and the state --------------
# The live tree can still be a legacy 2775 target (the homepage case before its
# first apply). The automatic rollback restores the previous tree and must
# apply the contract's exact owner/group/mode to it, not only the newer tree's
# mode at swap time; the mode assertion below is the non-root half, the
# root-only half is tests/vps-deploy-root.test.sh.
chmod 2775 "${TARGET}"
build_artifact v3
touch "${FAKE_DIR}/curl-fail"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "a failed health check fails the deploy"
assert_contains "${LAST_OUTPUT}" "health check failed" "the refusal names health"
assert_contains "${LAST_OUTPUT}" "rolling the swap back" "the helper rolled back"
assert_state "v1" "the previous tree is restored on health failure"
assert_eq "$(cat "${TARGET}/ladder.db")" "best score" "state is restored on health failure"
assert_contains "$(cat "${TARGET}/replays/r1")" "replay" "the preserve directory is restored"
assert_eq "$(stat -c '%a' "${TARGET}")" "755" "a failed-health rollback clears a legacy setgid bit from the restored target"
rm -f "${FAKE_DIR}/curl-fail"

# --- 10. a failed publish also rolls back --------------------------------
build_artifact v4
touch "${FAKE_DIR}/rsync-fail"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "a failed publish fails the deploy"
assert_contains "${LAST_OUTPUT}" "publishing failed" "the refusal names publishing"
assert_state "v1" "the previous tree is restored on publish failure"
rm -f "${FAKE_DIR}/rsync-fail"

# --- 11. an artifact over max_bytes is refused before the swap -----------
build_artifact v5
large="${SANDBOX}/large"
mkdir -p "${large}"
head -c 4096 /dev/zero >"${large}/index.html"
tar -czf "${ARTIFACT}" -C "${large}" .
write_config "$(id -un)" 100
run_helper demo
assert_ne "${LAST_STATUS}" "0" "an oversized artifact is refused"
assert_contains "${LAST_OUTPUT}" "over the" "the refusal names the size limit"
assert_state "v1" "the target is untouched by an oversized artifact"
write_config

# --- 12b. an artifact that ships a preserved path is refused before the move
build_artifact v6
printf 'artifact-owned state\n' >"${build}/ladder.db"
tar -czf "${ARTIFACT}" -C "${build}" .
run_helper demo
assert_ne "${LAST_STATUS}" "0" "an artifact shipping preserved state is refused"
assert_contains "${LAST_OUTPUT}" "artifact contains the preserved path" "the refusal names the conflict"
assert_state "v1" "the target is restored after the conflict"
assert_eq "$(cat "${TARGET}/ladder.db")" "best score" "the real state is not overwritten by the artifact"
assert_no_file "${TARGET}.previous" "the previous slot is consumed by the restored tree"

# --- 12c. staged files do not keep group/other write ----------------------
assert_eq "$(stat -c '%a' "${TARGET}/index.html")" "644" "the deployed file has go-w stripped"

# --- 12. a config that is not root-installed is refused in production ----
if [ "$(id -u)" -ne 0 ]; then
    LAST_STATUS=0
    (
        export PATH="${FAKEBIN}:${PATH}"
        export VPS_DEPLOY_FIXTURE=0
        export VPS_DEPLOY_ETC_DIR="${ETC}"
        # shellcheck source=vps/bin/vps-deploy
        . "${HELPER}"
        APP=demo
        load_config
    ) >"${LOG}" 2>&1 || LAST_STATUS=$?
    assert_ne "${LAST_STATUS}" "0" "a non-root-owned config is refused outside the fixture"
    assert_contains "$(cat "${LOG}")" "not root" "the refusal names the owner"
else
    printf 'SKIP root-ownership check (running as root)\n'
fi

# --- 13. the executed entry point refuses a non-root caller and prints help
if [ "$(id -u)" -ne 0 ]; then
    LAST_STATUS=0
    bash "${HELPER}" demo >"${LOG}" 2>&1 || LAST_STATUS=$?
    assert_ne "${LAST_STATUS}" "0" "the executed helper refuses a non-root caller"
    assert_contains "$(cat "${LOG}")" "must run as root" "the refusal names the root requirement"
    LAST_STATUS=0
    bash "${HELPER}" demo start >"${LOG}" 2>&1 || LAST_STATUS=$?
    assert_ne "${LAST_STATUS}" "0" "the executed helper refuses a non-root service verb"
    assert_contains "$(cat "${LOG}")" "must run as root" "the service verb names the root requirement"
fi
LAST_STATUS=0
bash "${HELPER}" --help >"${LOG}" 2>&1 || LAST_STATUS=$?
assert_status 0 "--help exits zero"
assert_contains "$(cat "${LOG}")" "Usage:" "--help prints the usage"
assert_contains "$(cat "${LOG}")" "vps-deploy <app>" "--help states the one privileged form"
assert_contains "$(cat "${LOG}")" "vps-deploy <app> start|stop|restart|status" \
    "--help states the bounded service verbs"

# --- 14. A6: health is a declared unit name, never a shell command ----------
write_config
sed -i 's|^health_url=.*|health_command=/bin/touch '"${SANDBOX}"'/pwned|' "${ETC}/demo.conf"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "a health_command is refused (the key no longer exists)"
assert_contains "${LAST_OUTPUT}" "unknown deploy key health_command" "the refusal names the unsupported command key"
assert_no_file "${SANDBOX}/pwned" "nothing was executed"

write_config
sed -i 's|^health_url=.*|health_unit=/bin/sh|' "${ETC}/demo.conf"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "a health path is refused"
assert_contains "${LAST_OUTPUT}" "must be a systemd unit name" "the refusal names the unit grammar"
assert_no_file "${SANDBOX}/pwned" "nothing was executed"

write_config
sed -i 's|^health_url=.*|health_unit=demo-selfcheck.service|; /^health_host=/d' "${ETC}/demo.conf"
build_artifact v7
run_helper demo
assert_status 0 "a declared health unit deploys"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl start demo-selfcheck.service" \
    "the helper starts the declared unit directly, without a shell"
assert_state "v7" "the health-unit deploy swapped the tree"
write_config

# --- 15. A7: staging is root-created; a raced/symlinked path is not reused --
outside="${SANDBOX}/outside-staging"
mkdir -p "${outside}"
ln -s "${outside}" "${STAGING}/demo.incoming"
build_artifact v8
run_helper demo
assert_status 0 "a pre-existing predictable staging symlink does not break or redirect the deploy"
assert_state "v8" "the deploy used a fresh mktemp tree"
assert_no_file "${outside}/index.html" "nothing was written through the symlink"
rm -f "${STAGING}/demo.incoming"

mv "${STAGING}" "${STAGING}.real"
ln -s "${STAGING}.real" "${STAGING}"
build_artifact v9
run_helper demo
assert_ne "${LAST_STATUS}" "0" "a symlinked staging base is refused"
assert_contains "${LAST_OUTPUT}" "staging_dir" "the refusal names staging"
assert_contains "${LAST_OUTPUT}" "is a symlink" "the refusal names the symlink"
assert_state "v8" "the target is untouched"
rm -f "${STAGING}"
mv "${STAGING}.real" "${STAGING}"

chmod 777 "${STAGING}"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "a group/other-writable staging base is refused"
assert_contains "${LAST_OUTPUT}" "group/other must not be able to write the staging base" "the refusal names the mode"
chmod 700 "${STAGING}"

# --- 16. A8: the unpacked total and free space bound the extraction --------
# Each file is individually small (under the limit); only their running sum
# crosses it, so this exercises the tar-table total and not the per-file net.
big="${SANDBOX}/big"
rm -rf "${big}"
mkdir -p "${big}"
for n in 1 2 3 4; do head -c 600 /dev/zero >"${big}/part-${n}"; done
tar -czf "${ARTIFACT}" -C "${big}" .
write_config "$(id -un)" 10485760 service 1000
run_helper demo
assert_ne "${LAST_STATUS}" "0" "an artifact whose unpacked total exceeds the limit is refused"
assert_contains "${LAST_OUTPUT}" "max_unpacked_bytes" "the refusal names the unpacked limit"
assert_state "v8" "the target is untouched by the oversized unpacked tree"
assert_eq "$(find "${STAGING}" -mindepth 1 -print -quit 2>/dev/null)" "" "nothing was extracted into staging"

write_config
build_artifact v10
printf '#!/bin/sh\necho 0\n' >"${FAKEBIN}/df"
chmod +x "${FAKEBIN}/df"
run_helper demo
assert_ne "${LAST_STATUS}" "0" "insufficient free space is refused"
assert_contains "${LAST_OUTPUT}" "bytes free" "the refusal names the free-space check"
assert_state "v8" "the target is untouched when the disk is full"
rm -f "${FAKEBIN}/df"

# --- 17. the four service verbs act only on the declared unit ------------
write_config
rm -f "${FAKE_STATE}/demo.service.active"
: >"${FAKE_LOG}"
run_main demo status
assert_status 0 "status succeeds while the unit is inactive"
assert_contains "${LAST_OUTPUT}" "demo.service: inactive (dead)" "status prints the inactive state"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl is-active demo.service" \
    "status asks systemctl is-active"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl show -p ActiveState,SubState demo.service" \
    "status asks systemctl show for both states"
assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl start" "status never starts a unit"

: >"${FAKE_LOG}"
run_main demo start
assert_status 0 "start succeeds"
assert_contains "${LAST_OUTPUT}" "starting demo.service (demo)" "start logs the action"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl start demo.service" "start calls systemctl directly"
assert_file_exists "${FAKE_STATE}/demo.service.active" "start made the unit active"

: >"${FAKE_LOG}"
run_main demo status
assert_status 0 "status succeeds while the unit is active"
assert_contains "${LAST_OUTPUT}" "demo.service: active (running)" "status prints the active state"
assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl start" "status is read-only"

: >"${FAKE_LOG}"
run_main demo restart
assert_status 0 "restart succeeds"
assert_contains "${LAST_OUTPUT}" "restarting demo.service (demo)" "restart logs the action"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl restart demo.service" \
    "restart calls systemctl directly"
assert_file_exists "${FAKE_STATE}/demo.service.active" "restart left the unit active"

: >"${FAKE_LOG}"
run_main demo stop
assert_status 0 "stop succeeds"
assert_contains "${LAST_OUTPUT}" "stopping demo.service (demo)" "stop logs the action"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl stop demo.service" "stop calls systemctl directly"
assert_no_file "${FAKE_STATE}/demo.service.active" "stop made the unit inactive"

# A start that systemd accepts but that never reaches active is a failure, and
# the wait is bounded: one initial check plus nine retries, not an open loop.
touch "${FAKE_DIR}/systemctl-no-activate"
rm -f "${FAKE_STATE}/demo.service.active"
: >"${FAKE_LOG}"
run_main demo start
assert_ne "${LAST_STATUS}" "0" "a start that never becomes active fails"
assert_contains "${LAST_OUTPUT}" "did not become active after start" "the wait failure is named"
assert_eq "$(grep -c 'systemctl is-active --quiet demo.service' "${FAKE_LOG}")" "10" \
    "the start wait is bounded at ten checks"
rm -f "${FAKE_DIR}/systemctl-no-activate"

# A kind=oneshot unit is inactive after a successful run, so a start or restart
# that systemctl accepts is the whole verdict: only a kind=service contract
# waits for active. The no-activate flag makes the fake behave like a completed
# oneshot, and the zero is-active calls are the gate itself.
write_config "$(id -un)" 1048576 oneshot 1048576
touch "${FAKE_DIR}/systemctl-no-activate"
rm -f "${FAKE_STATE}/demo.service.active"
for verb in start restart; do
    : >"${FAKE_LOG}"
    run_main demo "${verb}"
    assert_status 0 "a kind=oneshot ${verb} succeeds when systemctl returns 0"
    assert_contains "${LAST_OUTPUT}" "${verb}ing demo.service (demo)" \
        "the oneshot ${verb} logs the action"
    assert_contains "$(cat "${FAKE_LOG}")" "systemctl ${verb} demo.service" \
        "the oneshot ${verb} calls systemctl directly"
    assert_eq "$(grep -c 'systemctl is-active --quiet demo.service' "${FAKE_LOG}")" "0" \
        "a kind=oneshot ${verb} does not wait for active"
done
rm -f "${FAKE_DIR}/systemctl-no-activate"
write_config

# A contract may declare more than one service; every one is acted on.
write_config "$(id -un)" 1048576 service 1048576 "demo.service,worker.service"
rm -f "${FAKE_STATE}/demo.service.active" "${FAKE_STATE}/worker.service.active"
: >"${FAKE_LOG}"
run_main demo start
assert_status 0 "start handles every declared unit"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl start demo.service" "the first unit was started"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl start worker.service" "the second unit was started"
assert_file_exists "${FAKE_STATE}/demo.service.active" "the first unit is active"
assert_file_exists "${FAKE_STATE}/worker.service.active" "the second unit is active"

# --- 18. an app with no units refuses every service verb -----------------
write_config "$(id -un)" 1048576 static 1048576 ""
: >"${FAKE_LOG}"
run_main demo start
assert_ne "${LAST_STATUS}" "0" "an app with no units refuses start"
assert_contains "${LAST_OUTPUT}" "declares no .service units" "the no-unit refusal names the missing units"
assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl" "the no-unit refusal runs no systemctl"

: >"${FAKE_LOG}"
run_main demo status
assert_ne "${LAST_STATUS}" "0" "an app with no units refuses status"
assert_contains "${LAST_OUTPUT}" "declares no .service units" "the no-unit status refusal names the missing units"
assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl" "the no-unit status refusal runs no systemctl"

# --- 19. a timer is never controllable through a service verb ------------
write_config "$(id -un)" 1048576 service 1048576 "rumaq-scraper.timer"
for verb in start stop restart status; do
    : >"${FAKE_LOG}"
    run_main demo "${verb}"
    assert_ne "${LAST_STATUS}" "0" "a timer refuses ${verb}"
    assert_contains "${LAST_OUTPUT}" "is a timer" "the timer refusal is named for ${verb}"
    assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl" "the timer refusal runs no systemctl for ${verb}"
done

# The narrower .service check also refuses a socket/path/target unit.
write_config "$(id -un)" 1048576 service 1048576 "demo.socket"
run_main demo start
assert_ne "${LAST_STATUS}" "0" "a non-service unit is refused"
assert_contains "${LAST_OUTPUT}" "is not a .service unit" "the non-service refusal names the unit type"

# --- 20. the verb grammar is positional and bounded ----------------------
run_main demo bounce
assert_ne "${LAST_STATUS}" "0" "an unknown verb is refused"
assert_contains "${LAST_OUTPUT}" "unknown service verb 'bounce'" "the unknown verb is named"

run_main demo start stop
assert_ne "${LAST_STATUS}" "0" "two verbs are refused"
assert_contains "${LAST_OUTPUT}" "at most one service verb" "the two-verb refusal names the bound"

run_main start demo
assert_ne "${LAST_STATUS}" "0" "a verb before the app is refused"
assert_contains "${LAST_OUTPUT}" "must follow the app" "the verb-first refusal names the order"

run_main demo start --rollback
assert_ne "${LAST_STATUS}" "0" "a verb and --rollback are refused after the verb"
assert_contains "${LAST_OUTPUT}" "cannot be combined" "the mixed-mode refusal is named"

run_main --rollback demo start
assert_ne "${LAST_STATUS}" "0" "a verb and --rollback are refused with --rollback first"
assert_contains "${LAST_OUTPUT}" "cannot be combined" "the mixed-mode refusal is named in both orders"

# --- 21. the config must name the app the service verb was asked for ----
write_config
sed -i 's/^app=demo$/app=other/' "${ETC}/demo.conf"
: >"${FAKE_LOG}"
run_main demo start
assert_ne "${LAST_STATUS}" "0" "an app mismatch is refused"
assert_contains "${LAST_OUTPUT}" "does not match demo.conf" "the app mismatch is named"
assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl" "an app mismatch runs no systemctl"
write_config

# --- 22. the default deploy and --rollback dispatch through main ---------
# Neither mode has a verb: a dispatch that dropped either arm would exit 0
# without doing anything. Each is driven through the real CLI with its
# precondition missing first (so the refusal names the path the dispatch
# chose), then through a full flow that leaves the side effects behind.
write_config
rm -f "${ARTIFACT}"
rm -rf "${TARGET}.previous" "${TARGET}.failed"
: >"${FAKE_LOG}"
run_main demo
assert_ne "${LAST_STATUS}" "0" "a bare vps-deploy <app> with no artifact fails"
assert_contains "${LAST_OUTPUT}" "artifact ${ARTIFACT} is missing" \
    "a bare vps-deploy <app> takes the deploy path"
assert_state "v8" "a refused bare deploy does not swap the tree"
assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl" "a refused bare deploy runs no systemctl"

: >"${FAKE_LOG}"
run_main demo --rollback
assert_ne "${LAST_STATUS}" "0" "vps-deploy <app> --rollback with no previous tree fails"
assert_contains "${LAST_OUTPUT}" "nothing to roll back" \
    "vps-deploy <app> --rollback takes the rollback path"
assert_state "v8" "a refused rollback leaves the live tree in place"
assert_no_file "${TARGET}.failed" "a refused rollback creates no failed slot"
assert_not_contains "$(cat "${FAKE_LOG}")" "systemctl" "a refused rollback runs no systemctl"

build_artifact v11
: >"${FAKE_LOG}"
run_main demo
assert_status 0 "a bare vps-deploy <app> deploys"
assert_state "v11" "the bare deploy swapped the new tree into place"
assert_contains "$(cat "${TARGET}.previous/index.html")" "v8" "the bare deploy kept the previous tree"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl restart demo.service" \
    "the bare deploy restarted the declared unit"

: >"${FAKE_LOG}"
run_main demo --rollback
assert_status 0 "a bare vps-deploy <app> --rollback rolls back"
assert_state "v8" "the rollback restored the previous tree"
assert_file_exists "${TARGET}.failed/index.html" "the rollback kept the undone tree"
assert_contains "$(cat "${FAKE_LOG}")" "systemctl restart demo.service" \
    "the rollback restarted the declared unit"

# --- 23. ownership never reaches a preserved path ------------------------
# A rollback restores the previous tree with the preserved state already inside
# it, so a plain chown -R there would hand that state to target_owner. It is
# runtime data, not the artifact: RumaQ's browsers/ must stay rumaq-deploy's
# because that identity installs the Chromium revision a bumped
# playwright-core expects (the heal documented in ahaqqu/RumaQ-pipeline
# scripts/deploy/browser-revision.sh), and gunbatte's ladder.db must keep the
# owner that writes it. The fixture cannot chown, so VPS_TREE_CHOWN records
# every call and the case asserts on what the helper asked for. The recorder
# only ever sees the tree root under a recursive chown — that is the sweep that
# takes state — so a contract with a preserved path must hand over the tree path
# by path, and `-R` must never appear.
chown_log="${SANDBOX}/tree-chown.log"
cat >"${SANDBOX}/record-tree-chown" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"${VPS_TREE_CHOWN_LOG:?}"
STUB
chmod +x "${SANDBOX}/record-tree-chown"

# the state the cases preserve has to exist for the swap to carry it across
printf 'best score\n' >"${TARGET}/ladder.db"
mkdir -p "${TARGET}/replays"
printf 'replay\n' >"${TARGET}/replays/r1"

# 23a. a swap hands the artifact to target_owner and leaves state alone
build_artifact v9
: >"${chown_log}"
VPS_TREE_CHOWN="${SANDBOX}/record-tree-chown" VPS_TREE_CHOWN_LOG="${chown_log}" run_helper demo
assert_status 0 "a deploy with preserved state succeeds"
assert_contains "$(cat "${chown_log}")" "${STAGING}" \
    "a swap hands the staged artifact tree to the contract owner"
assert_contains "$(cat "${chown_log}")" "index.html" \
    "a swap walks the staged tree and hands each installed path to the contract owner"
assert_not_contains "$(cat "${chown_log}")" "-R" \
    "a contract with a preserved path is never applied with a recursive chown"
assert_not_contains "$(cat "${chown_log}")" "ladder.db" "a swap never chowns the preserved file"
assert_not_contains "$(cat "${chown_log}")" "replays" "a swap never chowns the preserved directory"

# 23b. the same on the rollback path, where the state is already back inside
# the restored tree and a chown -R would have taken it
build_artifact v10
touch "${FAKE_DIR}/curl-fail"
: >"${chown_log}"
VPS_TREE_CHOWN="${SANDBOX}/record-tree-chown" VPS_TREE_CHOWN_LOG="${chown_log}" run_helper demo
assert_ne "${LAST_STATUS}" "0" "the ownership case fails the deploy on purpose"
assert_contains "${LAST_OUTPUT}" "rolling the swap back" "the helper rolled back"
assert_contains "$(cat "${chown_log}")" "${TARGET}" \
    "a rollback still hands the restored artifact tree to the contract owner"
assert_contains "$(cat "${chown_log}")" "index.html" \
    "a rollback walks the restored tree and hands each artifact path to the contract owner"
assert_not_contains "$(cat "${chown_log}")" "-R" \
    "a rollback never sweeps the restored tree recursively"
assert_not_contains "$(cat "${chown_log}")" "ladder.db" "a rollback never chowns the preserved file"
assert_not_contains "$(cat "${chown_log}")" "replays" "a rollback never chowns the preserved directory"
rm -f "${FAKE_DIR}/curl-fail"

# 23c. a preserved name is literal even when it looks like a glob: -path
# matches with fnmatch, so `glob*state` must exclude that one directory and not
# every sibling it would match as a pattern
rm -f "${TARGET}/ladder.db"
rm -rf "${TARGET}/replays"
mkdir -p "${TARGET}/glob*state" "${TARGET}/globXstate"
printf 'kept\n' >"${TARGET}/glob*state/keep"
printf 'not-preserved\n' >"${TARGET}/globXstate/gone"
write_config "$(id -un)" 1048576 service 1048576 demo.service 'glob*state'
build_artifact v11
touch "${FAKE_DIR}/curl-fail"
: >"${chown_log}"
VPS_TREE_CHOWN="${SANDBOX}/record-tree-chown" VPS_TREE_CHOWN_LOG="${chown_log}" run_helper demo
assert_ne "${LAST_STATUS}" "0" "the glob-shaped name case fails the deploy on purpose"
assert_not_contains "$(cat "${chown_log}")" "glob*state" \
    "a preserved name with a glob character is matched literally"
assert_contains "$(cat "${chown_log}")" "globXstate" \
    "the name the pattern would have matched is still handed to the contract owner"
rm -f "${FAKE_DIR}/curl-fail"

finish
