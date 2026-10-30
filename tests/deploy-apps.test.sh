#!/usr/bin/env bash
# tests/deploy-apps.test.sh
#
# Invariant under test: the phase-2 host set — homepage, gunbatte, rumaq-scraper,
# the shared doctor, the deploy helper and the three deploy contracts — is
# installed from the repository with the same guarantees as KajianQ's set, and
# the two classes that must never be deleted by the applied-set diff (`once` and
# `dir`) really survive a row removal. A malformed deploy contract or a directory
# that reaches into another project's namespace refuses the whole transaction
# before anything is installed.
#
# The helper's own swap/rollback/traversal behaviour is tests/vps-deploy.test.sh;
# this file is about the applier's contract with those artifacts.

# shellcheck disable=SC2119  # bare run_apply uses the default install mode
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
make_stubs
make_root
make_env
make_repo

reset_fixture() {
    rm -rf "${ROOT}" "${REPO}" "${ORIGIN}"
    make_root
    make_env
    make_repo
}

assert_install_root_clean() {
    assert_no_file "${ROOT}/var/lib/vps/applied.tsv" "nothing is installed by a refused transaction"
    assert_no_file "${ROOT}/etc/nginx/sites-available/homepage.conf" "homepage site is not installed"
    assert_no_file "${ROOT}/etc/systemd/system/gunbatte.service" "gunbatte unit is not installed"
    assert_no_file "${ROOT}/usr/local/sbin/vps-deploy" "the deploy helper is not installed"
    assert_no_file "${ROOT}/etc/vps/deploy/homepage.conf" "the deploy contract is not installed"
}

# --- 1. the full new set installs, rendered, with the declared metadata -----
run_apply
assert_status 0 "the phase-2 set applies"
assert_file_exists "${ROOT}/etc/nginx/sites-available/homepage.conf" "homepage site installed"
assert_link_to "${ROOT}/etc/nginx/sites-enabled/homepage.conf" "/etc/nginx/sites-available/homepage.conf"
assert_file_exists "${ROOT}/etc/nginx/sites-available/gunbatte.conf" "gunbatte site installed"
assert_link_to "${ROOT}/etc/nginx/sites-enabled/gunbatte.conf" "/etc/nginx/sites-available/gunbatte.conf"
assert_file_exists "${ROOT}/etc/systemd/system/gunbatte.service" "gunbatte unit installed"
assert_file_exists "${ROOT}/etc/systemd/system/rumaq-scraper.service" "rumaq service installed"
assert_file_exists "${ROOT}/etc/systemd/system/rumaq-scraper-agent.service" "rumaq agent installed"
assert_file_exists "${ROOT}/etc/systemd/system/rumaq-scraper-selfcheck.service" "rumaq self-check installed"
assert_file_exists "${ROOT}/etc/systemd/system/rumaq-scraper.timer" "rumaq timer installed (disabled)"
assert_file_exists "${ROOT}/usr/local/sbin/vps-deploy" "deploy helper installed"
assert_file_exists "${ROOT}/usr/local/sbin/gunbatte-nginx-reconcile" "gunbatte reconcile helper installed"
assert_file_exists "${ROOT}/usr/local/sbin/rumaq-scraper-ingest-url" "rumaq ingest-url helper installed"
assert_file_exists "${ROOT}/srv/vps-ops/doctor.sh" "shared doctor installed"
assert_file_exists "${ROOT}/etc/vps/deploy/homepage.conf" "homepage deploy contract installed"
assert_file_exists "${ROOT}/etc/vps/deploy/gunbatte.conf" "gunbatte deploy contract installed"
assert_file_exists "${ROOT}/etc/vps/deploy/rumaq.conf" "rumaq deploy contract installed"
assert_file_exists "${ROOT}/etc/sudoers.d/homepage-deploy" "homepage grant installed"
assert_file_exists "${ROOT}/etc/sudoers.d/gunbatte-deploy" "gunbatte grant installed"
assert_file_exists "${ROOT}/etc/sudoers.d/rumaq-scraper-deploy" "rumaq grant installed"
assert_file_exists "${ROOT}/etc/homepage/proxy.env" "homepage env untouched"
assert_file_exists "${ROOT}/etc/gunbatte/proxy.env" "gunbatte env untouched"
assert_file_exists "${ROOT}/etc/kajianq/proxy.env" "kajianq env untouched"

assert_contains "$(cat "${ROOT}/etc/nginx/sites-available/homepage.conf")" \
    "server_name homepage.fixture.example.org" "homepage domain rendered"
assert_not_contains "$(cat "${ROOT}/etc/nginx/sites-available/homepage.conf")" \
    "__HOMEPAGE_DOMAIN__" "no homepage placeholder survives"
assert_contains "$(cat "${ROOT}/etc/nginx/sites-available/gunbatte.conf")" \
    "server_name play.gunbatte.fixture.example.org" "gunbatte game host rendered"
assert_not_contains "$(cat "${ROOT}/etc/nginx/sites-available/gunbatte.conf")" \
    "__GUNBATTE_GAME_HOST__" "no gunbatte placeholder survives"
assert_contains "$(cat "${ROOT}/etc/systemd/system/gunbatte.service")" \
    "User=kajianq-deploy" "gunbatte service user rendered"
assert_contains "$(cat "${ROOT}/etc/systemd/system/gunbatte.service")" \
    "ExecStart=${ROOT}/home/kajianq-deploy/gunbatte/gunbatte-server" "gunbatte binary path rendered"
assert_contains "$(cat "${ROOT}/etc/systemd/system/gunbatte.service")" \
    "--port 8321" "gunbatte port rendered"
assert_contains "$(cat "${ROOT}/etc/vps/deploy/homepage.conf")" "app=homepage" "homepage contract names the app"
assert_contains "$(cat "${ROOT}/etc/vps/deploy/gunbatte.conf")" "preserve=ladder.db replays" "gunbatte state is preserved"
assert_contains "$(cat "${ROOT}/etc/sudoers.d/gunbatte-deploy")" \
    "vps-deploy gunbatte" "the grant allows only the helper, only this app"

assert_eq "$(stat -c '%a' "${ROOT}/etc/vps/deploy/homepage.conf")" "600" "deploy contract is root-only"
assert_eq "$(stat -c '%a' "${ROOT}/srv/homepage")" "2775" "homepage target has the shared-group mode"
assert_eq "$(stat -c '%a' "${ROOT}/srv/rumaq-scraper.vps-staging")" "700" "rumaq staging is root-only"
assert_eq "$(stat -c '%a' "${ROOT}/etc/rumaq-scraper")" "750" "rumaq config dir is group-readable"

# The state records the two new classes, so a later removal can tell them apart.
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" \
    "homepage|once|/etc/nginx/sites-available/homepage.conf" "the once row is recorded"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" \
    "rumaq|dir|/srv/rumaq-scraper/browsers" "the browsers directory row is recorded"

# --- 2. a pass over the applied tree is a no-op and does not rewrite `once` -
before_inode="$(stat -c '%i' "${ROOT}/etc/nginx/sites-available/homepage.conf")"
run_apply
assert_status 0 "the second pass succeeds"
assert_contains "${LAST_OUTPUT}" "no changes to apply" "the second pass is a no-op"
assert_eq "$(stat -c '%i' "${ROOT}/etc/nginx/sites-available/homepage.conf")" \
    "${before_inode}" "the once file is not rewritten"

# --- 3. certbot/the operator owns the once file; the applier only fixes mode -
printf '\n# written by certbot, not by this repository\n' \
    >>"${ROOT}/etc/nginx/sites-available/homepage.conf"
chmod 600 "${ROOT}/etc/nginx/sites-available/homepage.conf"
run_apply
assert_status 0 "a once file with drifted metadata still applies"
assert_contains "$(cat "${ROOT}/etc/nginx/sites-available/homepage.conf")" \
    "written by certbot" "the once bytes are preserved"
assert_eq "$(stat -c '%a' "${ROOT}/etc/nginx/sites-available/homepage.conf")" \
    "644" "the declared once mode is restored"

# --- 4. deleting a once row stops managing it; it never deletes the file ----
python3 - "${REPO}/homepage/manifest" <<'PY'
import sys
p = sys.argv[1]
lines = [l for l in open(p) if not l.startswith(("artifact|once-render|nginx/homepage.conf",
                                                 "artifact|link|nginx/homepage.conf"))]
open(p, "w").writelines(lines)
PY
printf '\n# force a transaction so the applied set is rewritten\n' >>"${REPO}/ops/doctor.sh"
commit_repo "drop homepage site rows"
run_apply
assert_status 0 "a manifest row removal applies"
assert_file_exists "${ROOT}/etc/nginx/sites-available/homepage.conf" \
    "a once file survives the removal of its row"
assert_no_file "${ROOT}/etc/nginx/sites-enabled/homepage.conf" \
    "the link row is removed normally"
assert_not_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" \
    "homepage|once|/etc/nginx/sites-available/homepage.conf" \
    "the removed once row stops being managed"

# --- 5. deleting a dir row stops managing it; it never removes the tree -----
python3 - "${REPO}/ops/manifest" <<'PY'
import sys
p = sys.argv[1]
lines = [l for l in open(p) if not l.startswith("dir|")]
open(p, "w").writelines(lines)
PY
printf '\n# force a transaction so the applied set is rewritten\n' >>"${REPO}/ops/doctor.sh"
commit_repo "drop ops directories"
run_apply
assert_status 0 "a dir row removal applies"
assert_file_exists "${ROOT}/srv/vps-ops/doctor.sh" "the directory and its content survive"
assert_not_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "|dir|/srv/vps-ops" \
    "the dir row leaves the applied set"

# --- 6. a normal artifact row still converges by removal -------------------
python3 - "${REPO}/rumaq/manifest" <<'PY'
import sys
p = sys.argv[1]
lines = [l for l in open(p) if "systemd/rumaq-scraper.timer" not in l]
open(p, "w").writelines(lines)
PY
commit_repo "drop the rumaq timer"
run_apply
assert_status 0 "a normal removal applies"
assert_no_file "${ROOT}/etc/systemd/system/rumaq-scraper.timer" \
    "a normal file row is removed"

# --- 7. a deploy contract the helper cannot honour refuses the transaction --
reset_fixture
cat >>"${REPO}/homepage/deploy.conf" <<'EOF'
unknown_key=1
EOF
commit_repo "invalid deploy contract"
run_apply
assert_ne "${LAST_STATUS}" "0" "an unknown deploy key refuses the transaction"
assert_contains "${LAST_OUTPUT}" "unknown deploy key" "the refusal names the bad key"
assert_install_root_clean

# --- 8. a contract that names /etc or another tree is refused --------------
reset_fixture
sed -i 's|^target_dir=.*|target_dir=/etc/homepage|' "${REPO}/homepage/deploy.conf"
commit_repo "deploy target under /etc"
run_apply
assert_ne "${LAST_STATUS}" "0" "a deploy target under /etc is refused"
assert_contains "${LAST_OUTPUT}" "outside /etc" "the refusal names /etc"
assert_install_root_clean

# --- 9. a staging directory on another filesystem is refused ---------------
reset_fixture
sed -i 's|^staging_dir=.*|staging_dir=/var/tmp/homepage.incoming|' "${REPO}/homepage/deploy.conf"
commit_repo "staging on another filesystem"
run_apply
assert_ne "${LAST_STATUS}" "0" "a staging dir outside the target's parent is refused"
assert_contains "${LAST_OUTPUT}" "share a parent directory" "the refusal names the swap requirement"
assert_install_root_clean

# --- 10. a static app with units is refused --------------------------------
reset_fixture
sed -i 's|^units=$|units=homepage.service|' "${REPO}/homepage/deploy.conf"
commit_repo "static app with units"
run_apply
assert_ne "${LAST_STATUS}" "0" "units on a static app are refused"
assert_contains "${LAST_OUTPUT}" "static app declares no units" "the refusal names the kind mismatch"
assert_install_root_clean

# --- 11. a relative preserve path is refused ------------------------------
reset_fixture
sed -i 's|^preserve=.*|preserve=../ladder.db|' "${REPO}/rumaq/deploy.conf"
commit_repo "preserve escapes the tree"
run_apply
assert_ne "${LAST_STATUS}" "0" "a traversal in preserve is refused"
assert_contains "${LAST_OUTPUT}" "clean relative path" "the refusal names the path"
assert_install_root_clean

# --- 12. a directory row cannot reach another project's tree --------------
reset_fixture
printf 'dir|/srv/rumaq-scraper|kajianq-deploy|kajianq-deploy|755\n' >>"${REPO}/gunbatte/manifest"
commit_repo "gunbatte declares rumaq's tree"
run_apply
assert_ne "${LAST_STATUS}" "0" "a foreign directory row is refused"
assert_contains "${LAST_OUTPUT}" "does not carry project gunbatte" "the refusal names the namespace"
assert_install_root_clean

# --- 13. a loose or unfilled env file is refused ---------------------------
reset_fixture
sed -i 's|^HOMEPAGE_DOMAIN=.*|HOMEPAGE_DOMAIN=CHANGE_ME|' "${ROOT}/etc/homepage/proxy.env"
run_apply
assert_ne "${LAST_STATUS}" "0" "an unfilled env value is refused"
assert_contains "${LAST_OUTPUT}" "CHANGE_ME" "the refusal names the placeholder"
assert_install_root_clean

reset_fixture
chmod 644 "${ROOT}/etc/gunbatte/proxy.env"
run_apply
assert_ne "${LAST_STATUS}" "0" "a group/world-readable env file is refused"
assert_contains "${LAST_OUTPUT}" "must be 0600" "the refusal names the mode"
assert_install_root_clean

# --- 14. the once install is idempotent across a mode-only transaction -----
reset_fixture
run_apply
assert_status 0 "baseline applies"
printf 'operator-owned\n' >>"${ROOT}/srv/vps-ops/doctor.sh"
run_apply
assert_status 0 "a modified config file is rewritten"
assert_not_contains "$(cat "${ROOT}/srv/vps-ops/doctor.sh")" "operator-owned" \
    "config (not once) is authoritative"

finish
