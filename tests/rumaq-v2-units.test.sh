#!/usr/bin/env bash
# tests/rumaq-v2-units.test.sh
#
# Invariant under test (vps #56, the activation): the enable_now rows enable
# and start both RumaQ v2 app units in the same pass — a unit left disabled
# and inactive by hand is enabled and started again by the next apply. No
# service verb names rumaq-migrate.service: nothing ever enables it; it runs
# only as the app units' dependency. The positive control (a disable_now row
# re-asserts the pause on one unit) keeps that a verdict about the rows and
# not about the stub.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo
make_fake_systemctl

# --- 1. the activation enables and starts both units --------------------------
run_apply
assert_status 0 "the host set applies with the activation rows"
for unit in rumaq-web-api rumaq-worker rumaq-migrate; do
    assert_file_eq "${ROOT}/etc/systemd/system/${unit}.service" "${REPO}/rumaq/systemd/${unit}.service" \
        "${unit}.service is installed byte-identical"
    assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "rumaq|file|/etc/systemd/system/${unit}.service" \
        "the applied set records ${unit}.service"
done
for unit in rumaq-web-api rumaq-worker; do
    assert_file_exists "${SYSTEMCTL_STATE_DIR}/${unit}.service.enabled" \
        "enable_now enables ${unit}.service"
    assert_file_exists "${SYSTEMCTL_STATE_DIR}/${unit}.service.active" \
        "enable_now starts ${unit}.service"
    assert_contains "$(cat "${STUB_LOG}")" "systemctl enable --now ${unit}.service" \
        "the enablement of ${unit}.service is a declared enable_now"
done
# The stub log also records `systemd-analyze verify`, which names every
# installed unit: only systemctl verbs count here.
assert_eq "$(grep -c '^systemctl .*rumaq-migrate\.service' "${STUB_LOG}" || true)" "0" \
    "no systemctl verb names rumaq-migrate.service"

# --- 2. a settled tree plans the units unchanged, by name ---------------------
run_apply --dry-run
assert_status 0 "a dry-run renders the applied tree"
for unit in rumaq-web-api rumaq-worker rumaq-migrate; do
    assert_contains "${LAST_OUTPUT}" "unchanged  ${ROOT}/etc/systemd/system/${unit}.service (rumaq, config)" \
        "the dry-run leaves ${unit}.service unchanged"
done
for unit in rumaq-web-api rumaq-worker; do
    assert_contains "${LAST_OUTPUT}" "enable-now ${unit}.service (declared activation)" \
        "the dry-run names the activation of ${unit}.service"
done

# --- 3. positive control: a disable_now row re-asserts the pause --------------
sed -i 's/^enable_now|rumaq-web-api.service$/disable_now|rumaq-web-api.service/' "${REPO}/rumaq/manifest"
commit_repo "re-assert the declared pause by hand"
run_apply
assert_status 0 "the disable_now row applies"
assert_no_file "${SYSTEMCTL_STATE_DIR}/rumaq-web-api.service.enabled" \
    "disable_now disables the unit again"
assert_no_file "${SYSTEMCTL_STATE_DIR}/rumaq-web-api.service.active" \
    "disable_now stops the unit again"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/rumaq-worker.service.enabled" \
    "the untouched sibling stays enabled"
# The dry-run names the re-asserted pause, as the pause rows always have.
run_apply --dry-run
assert_status 0 "a dry-run renders the flipped tree"
assert_contains "${LAST_OUTPUT}" "disable-now rumaq-web-api.service (declared pause)" \
    "the dry-run names the re-asserted pause of the web API"

# --- 4. restoring the row activates the unit again -----------------------------
sed -i 's/^disable_now|rumaq-web-api.service$/enable_now|rumaq-web-api.service/' "${REPO}/rumaq/manifest"
commit_repo "restore the activation"
run_apply
assert_status 0 "the restored enable_now applies"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/rumaq-web-api.service.enabled" \
    "enable_now enables the unit again"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/rumaq-web-api.service.active" \
    "enable_now starts the unit again"

finish
