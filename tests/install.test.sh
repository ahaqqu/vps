#!/usr/bin/env bash
# tests/install.test.sh
#
# Invariant under test: a guarded apply from a clean protected checkout installs
# exactly the manifest's artifacts — rendered bytes, ownership-independent mode,
# symlink — records them as one applied transaction, and a second pass over an
# unchanged tree writes nothing at all (no rewrite, no transaction, no reboot of
# a service). The trap: an idempotency bug that re-stamps mtimes, because the
# deployed project reads a unit's mtime as "this definition changed".

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo

run_apply
assert_status 0 "first apply"
assert_contains "${LAST_OUTPUT}" "applied " "first apply reports a transaction"

# --- faithful bytes ----------------------------------------------------------
assert_file_eq "${ROOT}/etc/systemd/system/kajianq-api.service" \
    "${REPO}/kajianq/systemd/kajianq-api.service" "api unit is installed verbatim"
assert_file_eq "${ROOT}/etc/sudoers.d/kajianq-deploy" \
    "${REPO}/kajianq/sudoers/kajianq-deploy" "sudoers grant is installed verbatim"
assert_file_eq "${ROOT}/usr/local/sbin/kajianq-backup-pending" \
    "${REPO}/kajianq/backup/kajianq-backup-pending.sh" "backup marker is installed verbatim"
assert_file_eq "${ROOT}/etc/postgresql/16/main/conf.d/99-kajianq.conf" \
    "${REPO}/kajianq/postgres/99-kajianq.conf" "postgres posture lands in the versioned dir"

# --- the render --------------------------------------------------------------
site="${ROOT}/etc/nginx/sites-available/kajianq.conf"
assert_file_exists "${site}"
if grep -qE '__KAJIANQ_[A-Z_]+__' "${site}"; then
    bad "rendered site has an unsubstituted placeholder: $(grep -oE '__KAJIANQ_[A-Z_]+__' "${site}" | sort -u | tr '\n' ' ')"
else
    ok
fi
assert_contains "$(cat "${site}")" "server_name fixture-secret-host.example.org;" "site carries the env domain"
assert_contains "$(cat "${site}")" "${ROOT}/certs/fullchain.pem" "site carries the env certificate path"
assert_contains "$(cat "${site}")" "proxy_pass http://127.0.0.1:8787;" "site carries the env upstream"
assert_link_to "${ROOT}/etc/nginx/sites-enabled/kajianq.conf" \
    "/etc/nginx/sites-available/kajianq.conf"

# --- modes -------------------------------------------------------------------
assert_eq "$(stat -c '%a' "${ROOT}/etc/systemd/system/kajianq-api.service")" "644" "unit mode"
assert_eq "$(stat -c '%a' "${ROOT}/usr/local/sbin/kajianq-backup-pending")" "755" "marker mode"
assert_eq "$(stat -c '%a' "${ROOT}/etc/sudoers.d/kajianq-deploy")" "440" "sudoers mode"

# --- the nginx spill directories' posture ------------------------------------
# The fixture cannot chown, so the manifest rows carry the owner half and the
# applied modes carry the rest. The parent must stay root-owned and not
# worker-writable: a worker-writable parent lets the worker replace a leaf with
# a symlink that `nginx -t`'s root chown would then follow.
spill_rows="$(grep '^dir|/var/lib/kajianq' "${REPO}/kajianq/manifest")"
assert_contains "${spill_rows}" "dir|/var/lib/kajianq|root|root|755" "the spill parent is root-owned 0755"
assert_contains "${spill_rows}" "dir|/var/lib/kajianq/nginx-client-body|www-data|www-data|700" "the client-body leaf is worker-owned 0700"
assert_contains "${spill_rows}" "dir|/var/lib/kajianq/nginx-proxy|www-data|www-data|700" "the proxy leaf is worker-owned 0700"
assert_eq "$(stat -c '%a' "${ROOT}/var/lib/kajianq")" "755" "spill parent mode"
assert_eq "$(stat -c '%a' "${ROOT}/var/lib/kajianq/nginx-client-body")" "700" "client-body mode"
assert_eq "$(stat -c '%a' "${ROOT}/var/lib/kajianq/nginx-proxy")" "700" "proxy mode"

# --- evidence ----------------------------------------------------------------
assert_file_exists "${ROOT}/var/lib/vps/applied"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied")" "commit=$(git -C "${REPO}" rev-parse HEAD)" \
    "state records the applied commit"
txn_count="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | wc -l)"
assert_eq "${txn_count}" "1" "one transaction"
txn="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d)"
assert_contains "$(cat "${txn}/meta")" "status=applied" "transaction marked applied"
assert_contains "$(cat "${txn}/journal")" "link|${ROOT}/etc/nginx/sites-enabled/kajianq.conf" \
    "journal records the link"
assert_contains "$(cat "${txn}/journal")" "create|${ROOT}/etc/systemd/system/kajianq-api.service" \
    "journal records the create"

# The env value is root-only; it is rendered into the site, never logged.
assert_not_contains "${LAST_OUTPUT}" "fixture-secret-host.example.org" "env value never reaches the log"
assert_contains "$(cat "${STUB_LOG}")" "nginx -t -c" "rendered site was validated with nginx -t"
assert_contains "$(cat "${STUB_LOG}")" "systemd-analyze verify" "units were validated"
assert_contains "$(cat "${STUB_LOG}")" "visudo -cf" "grant was validated"
assert_contains "${LAST_OUTPUT}" "fixture: would run: nginx -t; systemctl reload nginx" "nginx reload is planned"
assert_contains "${LAST_OUTPUT}" "fixture: would run: systemctl restart postgresql" \
    "postgres restart is planned because its config changed"

# --- the idempotency trap ----------------------------------------------------
inode_before="$(stat -c '%i' "${ROOT}/etc/systemd/system/kajianq-api.service")"
run_apply
assert_status 0 "second apply"
assert_contains "${LAST_OUTPUT}" "no changes to apply" "second apply is a no-op pass"
assert_eq "$(stat -c '%i' "${ROOT}/etc/systemd/system/kajianq-api.service")" "${inode_before}" \
    "unchanged artifact was not rewritten"
txn_count="$(find "${ROOT}/var/lib/vps/transactions" -mindepth 1 -maxdepth 1 -type d | wc -l)"
assert_eq "${txn_count}" "1" "a no-op pass does not create a transaction"
assert_file_exists "${ROOT}/var/lib/vps/last_pass"

finish
