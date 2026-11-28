#!/usr/bin/env bash
# tests/rumaq-v2-units.test.sh
#
# Invariant under test (vps #54): the three RumaQ v2 units are installed inert.
# A fixture apply installs them byte-identical, enables nothing, and the two
# disable_now rows re-assert the declared pause in the same pass: a unit
# enabled or started by hand is disabled and stopped again. No service verb
# names rumaq-migrate.service: it runs only as the app units' dependency. The
# positive control (an enable_now row does start a unit) keeps "nothing enables
# it" a verdict about the rows and not about the stub.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo
make_fake_systemctl

# Both v2 app units enabled and started by hand before this pass.
for unit in rumaq-web-api.service rumaq-worker.service; do
    : >"${SYSTEMCTL_STATE_DIR}/${unit}.enabled"
    : >"${SYSTEMCTL_STATE_DIR}/${unit}.active"
done

# --- 1. the units install inert; the hand-started ones are stopped -----------
run_apply
assert_status 0 "the host set applies with the v2 units"
for unit in rumaq-web-api rumaq-worker rumaq-migrate; do
    assert_file_eq "${ROOT}/etc/systemd/system/${unit}.service" "${REPO}/rumaq/systemd/${unit}.service" \
        "${unit}.service is installed byte-identical"
    assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "rumaq|file|/etc/systemd/system/${unit}.service" \
        "the applied set records ${unit}.service"
    assert_no_file "${SYSTEMCTL_STATE_DIR}/${unit}.service.enabled" "${unit}.service is not enabled"
    assert_no_file "${SYSTEMCTL_STATE_DIR}/${unit}.service.active" "${unit}.service is not active"
done
for unit in rumaq-web-api rumaq-worker; do
    assert_contains "$(cat "${STUB_LOG}")" "systemctl disable --now ${unit}.service" \
        "the hand-started ${unit}.service is disabled and stopped by the declared pause"
done
# The stub log also records `systemd-analyze verify`, which names every
# installed unit: only systemctl verbs count here.
assert_eq "$(grep -c '^systemctl .*rumaq-migrate\.service' "${STUB_LOG}" || true)" "0" \
    "no systemctl verb names rumaq-migrate.service"

# --- 2. the plan of a settled tree names the pauses and changes nothing -------
run_apply --dry-run
assert_status 0 "a dry-run renders the applied tree"
for unit in rumaq-web-api rumaq-worker rumaq-migrate; do
    assert_contains "${LAST_OUTPUT}" "unchanged  ${ROOT}/etc/systemd/system/${unit}.service (rumaq, config)" \
        "the dry-run leaves ${unit}.service unchanged"
done
for unit in rumaq-web-api rumaq-worker; do
    assert_contains "${LAST_OUTPUT}" "disable-now ${unit}.service (declared pause)" \
        "the dry-run names the declared pause of ${unit}.service"
done

# --- 3. positive control: an enable_now row does start the unit --------------
sed -i 's/^disable_now|rumaq-web-api.service$/enable_now|rumaq-web-api.service/' "${REPO}/rumaq/manifest"
commit_repo "start the web API by hand"
run_apply
assert_status 0 "the enable_now row applies"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/rumaq-web-api.service.enabled" \
    "enable_now enables the unit"
assert_file_exists "${SYSTEMCTL_STATE_DIR}/rumaq-web-api.service.active" \
    "enable_now starts the unit"

# --- 4. restoring the row pauses it again ------------------------------------
sed -i 's/^enable_now|rumaq-web-api.service$/disable_now|rumaq-web-api.service/' "${REPO}/rumaq/manifest"
commit_repo "restore the declared pause"
run_apply
assert_status 0 "the restored pause applies"
assert_no_file "${SYSTEMCTL_STATE_DIR}/rumaq-web-api.service.enabled" \
    "the declared pause disables the unit again"
assert_no_file "${SYSTEMCTL_STATE_DIR}/rumaq-web-api.service.active" \
    "the declared pause stops the unit again"

finish
