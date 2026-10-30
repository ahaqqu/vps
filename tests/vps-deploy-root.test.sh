#!/usr/bin/env bash
# tests/vps-deploy-root.test.sh
#
# The ownership half of the automatic-rollback contract. The primary fixture
# suite (tests/vps-deploy.test.sh) runs as an ordinary user and cannot chown, so
# it can assert the restored mode but not the owner/group. This file runs the
# same fixture helper as root and pre-sets the live target to another identity's
# 2775 tree — the legacy homepage posture — then drives the post-swap failures
# that call rollback_swap. The restored tree must come back root:root 755, the
# contract's exact posture, not the metadata the legacy tree carried.
#
# CI runs it through sudo; a local non-root run prints SKIP and exits 0.
#
# Run: sudo bash tests/vps-deploy-root.test.sh

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

if [ "$(id -u)" -ne 0 ]; then
    printf 'SKIP %s (requires root; CI runs it through sudo)\n' "$(basename "$0")"
    exit 0
fi

new_sandbox
HELPER="${REPO_UNDER_TEST}/vps/bin/vps-deploy"
FAKEBIN="${SANDBOX}/fakebin"
FAKE_DIR="${SANDBOX}/flags"
ETC="${SANDBOX}/etc/vps/deploy"
LOCK="${SANDBOX}/lock"
TARGET="${SANDBOX}/srv/demo"
STAGING="${SANDBOX}/srv/demo.vps-staging"
PUBLISH="${SANDBOX}/www"
ARTIFACT="${SANDBOX}/incoming/demo.tar.gz"
LEGACY_USER="nobody"
LEGACY_GROUP="$(id -gn "${LEGACY_USER}")"

mkdir -p "${FAKEBIN}" "${FAKE_DIR}" "${ETC}" "${LOCK}" "${STAGING}" \
    "${SANDBOX}/srv" "${SANDBOX}/incoming" "${PUBLISH}"
chmod 700 "${STAGING}"

make_fakes() {
    cat >"${FAKEBIN}/curl" <<'STUB'
#!/bin/sh
[ -e "${FAKE_DIR:?}/curl-fail" ] && exit 7
exit 0
STUB
    cat >"${FAKEBIN}/rsync" <<'STUB'
#!/bin/sh
[ -e "${FAKE_DIR:?}/rsync-fail" ] && exit 1
exit 0
STUB
    cat >"${FAKEBIN}/logger" <<'STUB'
#!/bin/sh
exit 0
STUB
    cat >"${FAKEBIN}/sleep" <<'STUB'
#!/bin/sh
exit 0
STUB
    chmod +x "${FAKEBIN}"/*
}

write_config() {
    local publish="$1"
    cat >"${ETC}/demo.conf" <<EOF
app=demo
kind=static
service_user=www-data
target_dir=${TARGET}
staging_dir=${STAGING}
artifact=${ARTIFACT}
upload_user=root
units=
health_url=http://127.0.0.1:9/health
health_retries=1
preserve=
publish=${publish}
target_owner=root
target_group=root
target_mode=755
max_bytes=1048576
max_unpacked_bytes=1048576
EOF
    chmod 600 "${ETC}/demo.conf"
    chown root:root "${ETC}/demo.conf"
}

build_artifact() {
    local version="$1"
    local build="${SANDBOX}/build"
    rm -rf "${build}"
    mkdir -p "${build}/website"
    printf '%s\n' "${version}" >"${build}/index.html"
    printf 'site-%s\n' "${version}" >"${build}/website/index.html"
    tar -czf "${ARTIFACT}" -C "${build}" .
    chmod 644 "${ARTIFACT}"
    chown root:root "${ARTIFACT}"
}

# make_legacy_target <version> — the live tree before the swap: the content the
# rollback must restore, owned by another identity with the legacy setgid bit.
make_legacy_target() {
    local version="$1"
    rm -rf "${TARGET}"
    mkdir -p "${TARGET}"
    printf '%s\n' "${version}" >"${TARGET}/index.html"
    chown -R "${LEGACY_USER}:${LEGACY_GROUP}" "${TARGET}"
    chmod 2775 "${TARGET}"
}

run_helper() {
    LAST_STATUS=0
    (
        export PATH="${FAKEBIN}:${PATH}"
        export VPS_DEPLOY_FIXTURE=1
        export VPS_DEPLOY_ETC_DIR="${ETC}"
        export VPS_DEPLOY_LOCK_DIR="${LOCK}"
        export FAKE_DIR
        # shellcheck source=vps/bin/vps-deploy
        . "${HELPER}"
        APP=demo
        load_config
        do_deploy
    ) >"${LOG}" 2>&1 || LAST_STATUS=$?
    LAST_OUTPUT="$(cat "${LOG}")"
}

assert_restored_posture() {
    local what="$1"
    assert_eq "$(cat "${TARGET}/index.html" 2>/dev/null)" "legacy" \
        "${what}: the previous tree is back"
    assert_eq "$(stat -c '%U:%G' "${TARGET}")" "root:root" \
        "${what}: the restored target has the contract's owner and group"
    assert_eq "$(stat -c '%a' "${TARGET}")" "755" \
        "${what}: the restored target has the contract's exact mode"
}

make_fakes
build_artifact v2

# --- 1. a failed health check rolls the legacy target back to the contract --
make_legacy_target legacy
assert_eq "$(stat -c '%U:%G' "${TARGET}")" "${LEGACY_USER}:${LEGACY_GROUP}" \
    "the health case starts from a legacy owner"
write_config ""
touch "${FAKE_DIR}/curl-fail"
run_helper
assert_ne "${LAST_STATUS}" "0" "a failed health check fails the deploy"
assert_contains "${LAST_OUTPUT}" "health check failed" "the health failure is reported"
assert_contains "${LAST_OUTPUT}" "rolling the swap back" "the helper rolled the swap back"
assert_restored_posture "a failed-health rollback"
rm -f "${FAKE_DIR}/curl-fail"

# --- 2. a failed publish takes the same automatic path ---------------------
make_legacy_target legacy
assert_eq "$(stat -c '%U:%G' "${TARGET}")" "${LEGACY_USER}:${LEGACY_GROUP}" \
    "the publish case starts from a legacy owner"
write_config "website:${PUBLISH}"
touch "${FAKE_DIR}/rsync-fail"
run_helper
assert_ne "${LAST_STATUS}" "0" "a failed publish fails the deploy"
assert_contains "${LAST_OUTPUT}" "publishing failed" "the publish failure is reported"
assert_restored_posture "a failed-publish rollback"
rm -f "${FAKE_DIR}/rsync-fail"

finish
