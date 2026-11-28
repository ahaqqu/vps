#!/usr/bin/env bash
# tests/deploy-apps.test.sh
#
# Invariant under test: the host set — homepage, gunbatte, rumaq-scraper,
# the shared doctor, the deploy helper and the four deploy contracts — is
# installed from the repository with the same guarantees as KajianQ's set, and
# the two classes that must never be deleted by the applied-set diff (`once` and
# `dir`) really survive a row removal. A malformed deploy contract or a directory
# that reaches into another project's namespace refuses the whole transaction
# before anything is installed.
#
# The helper's own swap/rollback/traversal behaviour is tests/vps-deploy.test.sh;
# this file is about the applier's contract with those artifacts.

# shellcheck disable=SC2119  # bare run_apply uses the default install mode
# shellcheck disable=SC2030,SC2031  # loop variables inside the helper subshell are intentional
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
assert_status 0 "the host set applies"
assert_file_exists "${ROOT}/etc/nginx/sites-available/homepage.conf" "homepage site installed"
assert_link_to "${ROOT}/etc/nginx/sites-enabled/homepage.conf" "/etc/nginx/sites-available/homepage.conf"
assert_file_exists "${ROOT}/etc/nginx/sites-available/gunbatte.conf" "gunbatte site installed"
assert_link_to "${ROOT}/etc/nginx/sites-enabled/gunbatte.conf" "/etc/nginx/sites-available/gunbatte.conf"
assert_file_exists "${ROOT}/etc/systemd/system/gunbatte.service" "gunbatte unit installed"
assert_file_exists "${ROOT}/etc/systemd/system/rumaq-scraper.service" "rumaq service installed"
assert_file_exists "${ROOT}/etc/systemd/system/rumaq-scraper-agent.service" "rumaq agent installed"
assert_file_exists "${ROOT}/etc/systemd/system/rumaq-scraper-selfcheck.service" "rumaq self-check installed"
assert_file_exists "${ROOT}/etc/systemd/system/rumaq-scraper.timer" "rumaq timer installed (paused, with its definition retained)"
assert_file_exists "${ROOT}/usr/local/sbin/vps-deploy" "deploy helper installed"
assert_file_exists "${ROOT}/usr/local/sbin/gunbatte-nginx-reconcile" "gunbatte reconcile helper installed"
assert_no_file "${ROOT}/usr/local/sbin/rumaq-scraper-ingest-url" "the retired rumaq ingest-url helper is not installed"
assert_file_exists "${ROOT}/srv/vps-ops/doctor.sh" "shared doctor installed"
# The shared gate's rows declare root:root 755; the fixture owner stays the
# test user, so this pins the mode the applier converges.
assert_eq "$(stat -c '%a' "${ROOT}/srv/vps-ops")" "755" "the ops directory is 755, not group-writable"
assert_eq "$(stat -c '%a' "${ROOT}/srv/vps-ops/doctor.sh")" "755" "the doctor is executable"
case "$(stat -c '%A' "${ROOT}/srv/vps-ops")" in
    *s*) bad "the ops directory still has setgid" ;;
    *) ok ;;
esac
assert_file_exists "${ROOT}/etc/vps/deploy/homepage.conf" "homepage deploy contract installed"
assert_file_exists "${ROOT}/etc/vps/deploy/gunbatte.conf" "gunbatte deploy contract installed"
assert_file_exists "${ROOT}/etc/vps/deploy/rumaq.conf" "rumaq deploy contract installed"
assert_file_exists "${ROOT}/etc/sudoers.d/homepage-deploy" "homepage grant installed"
assert_file_exists "${ROOT}/etc/sudoers.d/gunbatte-deploy" "gunbatte grant installed"
assert_file_exists "${ROOT}/etc/sudoers.d/rumaq-deploy" "rumaq grant installed"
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

# The installed grant carries the four new bounded service verbs for its own
# app, exactly once each, and no wildcard. A malformed/duplicated line would
# still pass visudo, so the rendered bytes are counted here.
for app in homepage gunbatte rumaq kajianq autq autq-staging; do
    grant="${ROOT}/etc/sudoers.d/${app}-deploy"
    for verb in start stop restart status; do
        assert_contains "$(cat "${grant}")" "/usr/local/sbin/vps-deploy ${app} ${verb}" \
            "the ${app} grant renders the ${verb} verb"
    done
    assert_eq "$(grep -cE "/usr/local/sbin/vps-deploy ${app} (start|stop|restart|status)," "${grant}")" \
        "4" "the ${app} grant renders exactly four service-verb lines"
    assert_not_contains "$(cat "${grant}")" "vps-deploy ${app} *" \
        "the ${app} grant uses no wildcard for the service verbs"
done

# KajianQ's installed grant is exactly nine commands: the helper owns the API
# restart, so no raw `systemctl restart` line survives; the cron start and the
# two read-only diagnostics do. Normalising the continuations is the only way
# to compare the whole list, so a dropped, added or reordered entry fails here.
KJ_GRANT="${ROOT}/etc/sudoers.d/kajianq-deploy"
assert_not_contains "$(cat "${KJ_GRANT}")" "systemctl restart kajianq-api.service" \
    "the installed KajianQ grant carries no raw API restart"
kj_expected="/usr/local/sbin/vps-deploy kajianq
/usr/local/sbin/vps-deploy kajianq --rollback
/usr/local/sbin/vps-deploy kajianq start
/usr/local/sbin/vps-deploy kajianq stop
/usr/local/sbin/vps-deploy kajianq restart
/usr/local/sbin/vps-deploy kajianq status
/usr/bin/systemctl start kajianq-cron.service
/usr/sbin/nginx -t
/usr/bin/certbot certificates"
kj_rule="$(sed -n '/ALL=(root) NOPASSWD:/,$p' "${KJ_GRANT}" | tr -d '\\\n')"
assert_eq "$(printf '%s\n' "${kj_rule#*NOPASSWD: }" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" \
    "${kj_expected}" "the installed KajianQ grant carries exactly the nine commands, in order"

assert_eq "$(stat -c '%a' "${ROOT}/etc/vps/deploy/homepage.conf")" "600" "deploy contract is root-only"
assert_file_exists "${ROOT}/etc/vps/deploy/kajianq.conf" "kajianq deploy contract installed"
assert_eq "$(stat -c '%a' "${ROOT}/etc/vps/deploy/kajianq.conf")" "600" "kajianq deploy contract is root-only"
assert_contains "$(cat "${ROOT}/etc/vps/deploy/kajianq.conf")" "target_dir=/srv/kajianq" \
    "kajianq contract names its target"
assert_contains "$(cat "${ROOT}/etc/vps/deploy/kajianq.conf")" "units=kajianq-api.service" \
    "kajianq contract names its API unit"
# The fixture cannot chown, so the mode is the installed half and the manifest
# row is the ownership half; the helper refuses a staging base that is not root.
assert_eq "$(stat -c '%a' "${ROOT}/srv/kajianq.vps-staging")" "700" "kajianq staging is root-only"
assert_contains "$(cat "${ROOT}/etc/vps/deploy/kajianq.conf")" "staging_dir=/srv/kajianq.vps-staging" \
    "kajianq contract names the staging base"
assert_contains "$(cat "${REPO}/kajianq/manifest")" \
    "dir|/srv/kajianq.vps-staging|root|root|700" "the manifest declares the staging base root:root 700"
assert_eq "$(stat -c '%a' "${ROOT}/srv/homepage")" "755" "homepage target is root-owned and not group-writable"
assert_eq "$(stat -c '%a' "${ROOT}/srv/rumaq-scraper.vps-staging")" "700" "rumaq staging is root-only"
assert_eq "$(stat -c '%a' "${ROOT}/etc/rumaq")" "750" "rumaq config dir is group-readable"
assert_eq "$(stat -c '%a' "${ROOT}/etc/rumaq/scraper.env")" "600" "rumaq's single env file stays root-only"
assert_no_file "${ROOT}/etc/rumaq-scraper" "the retired rumaq config dir is not created"
assert_contains "$(cat "${ROOT}/etc/systemd/system/rumaq-scraper.service")" \
    "EnvironmentFile=/etc/rumaq/scraper.env" "the nightly unit reads the single env file"
# A oneshot has no start timeout by default; a hung activation parks the timer
# (issue #23), so the installed unit must bound both phases.
assert_contains "$(cat "${ROOT}/etc/systemd/system/rumaq-scraper.service")" \
    "TimeoutStartSec=150min" "the installed nightly unit bounds its start"
assert_contains "$(cat "${ROOT}/etc/systemd/system/rumaq-scraper.service")" \
    "TimeoutStopSec=60s" "the installed nightly unit bounds its stop"
# Owner decision: the nightly and the agent throttle at 900M and are killed at
# 1.2G; the self-check keeps the looser 1536M/2G pair so the deploy gate cannot
# fail below the run it proves. The 1G cap from issue #25 must not return on
# any unit.
for unit in rumaq-scraper rumaq-scraper-agent; do
    assert_contains "$(cat "${ROOT}/etc/systemd/system/${unit}.service")" \
        "MemoryHigh=900M" "the installed ${unit} unit carries the 900M watermark"
    assert_contains "$(cat "${ROOT}/etc/systemd/system/${unit}.service")" \
        "MemoryMax=1.2G" "the installed ${unit} unit carries the 1.2G ceiling"
    assert_not_contains "$(cat "${ROOT}/etc/systemd/system/${unit}.service")" \
        "MemoryMax=2G" "the installed ${unit} unit does not keep the 2G ceiling"
done
assert_contains "$(cat "${ROOT}/etc/systemd/system/rumaq-scraper-selfcheck.service")" \
    "MemoryHigh=1536M" "the installed self-check keeps the looser watermark"
assert_contains "$(cat "${ROOT}/etc/systemd/system/rumaq-scraper-selfcheck.service")" \
    "MemoryMax=2G" "the installed self-check keeps the looser ceiling"
for unit in rumaq-scraper rumaq-scraper-agent rumaq-scraper-selfcheck; do
    assert_not_contains "$(cat "${ROOT}/etc/systemd/system/${unit}.service")" \
        "MemoryMax=1G" "the installed ${unit} unit does not carry the 1G ceiling"
done
assert_contains "$(cat "${ROOT}/etc/systemd/system/rumaq-scraper-agent.service")" \
    "EnvironmentFile=/etc/rumaq/scraper.env" "the agent reads the single env file"
assert_contains "$(cat "${ROOT}/etc/systemd/system/rumaq-scraper-selfcheck.service")" \
    "EnvironmentFile=/etc/rumaq/scraper.env" "the self-check reads the single env file"

# The state records the two new classes, so a later removal can tell them apart.
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" \
    "homepage|once|/etc/nginx/sites-available/homepage.conf" "the once row is recorded"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" \
    "rumaq|dir|/srv/rumaq-scraper/browsers" "the browsers directory row is recorded"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" \
    "rumaq|dir|/etc/rumaq" "the single config directory row is recorded"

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
lines = [l for l in open(p) if "systemd/rumaq-scraper.timer" not in l
         and "disable_now|rumaq-scraper.timer" not in l]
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
assert_contains "${LAST_OUTPUT}" "root-owned staging base" "the refusal names the staging requirement"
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
assert_contains "${LAST_OUTPUT}" "directory namespace" "the refusal names the namespace"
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

# --- 15. a dir row can never reach /etc or a shared host tree --------------
reset_fixture
printf 'dir|/etc|root|root|755\n' >>"${REPO}/homepage/manifest"
commit_repo "homepage declares /etc"
run_apply
assert_ne "${LAST_STATUS}" "0" "a dir row under /etc is refused"
assert_contains "${LAST_OUTPUT}" "directory namespace" "the /etc refusal names the namespace"
assert_install_root_clean

reset_fixture
printf 'dir|/srv/homepage/../etc|root|root|755\n' >>"${REPO}/homepage/manifest"
commit_repo "homepage declares a traversing dir"
run_apply
assert_ne "${LAST_STATUS}" "0" "a traversing dir row is refused"
assert_contains "${LAST_OUTPUT}" "absolute and clean" "the traversal refusal names the rule"
assert_install_root_clean

# host/ and ops/ are not exempt from the namespace: host has no directory
# namespace at all, ops has exactly /srv/vps-ops.
reset_fixture
printf 'dir|/etc/logrotate.d|root|root|755\n' >>"${REPO}/host/manifest"
commit_repo "host declares /etc/logrotate.d"
run_apply
assert_ne "${LAST_STATUS}" "0" "host cannot declare a directory row outside its namespace"
assert_contains "${LAST_OUTPUT}" "directory namespace" "the host refusal names the namespace"
assert_install_root_clean

reset_fixture
printf 'dir|/srv/not-ops|root|root|755\n' >>"${REPO}/ops/manifest"
commit_repo "ops declares a foreign tree"
run_apply
assert_ne "${LAST_STATUS}" "0" "ops cannot declare a directory outside /srv/vps-ops"
assert_contains "${LAST_OUTPUT}" "directory namespace" "the ops refusal names the namespace"
assert_install_root_clean

# --- 16. a symlinked component is refused before chmod/chown ---------------
reset_fixture
rm -rf "${ROOT}/srv/homepage"
mkdir -p "${SANDBOX}/outside-homepage"
ln -s "${SANDBOX}/outside-homepage" "${ROOT}/srv/homepage"
run_apply
assert_ne "${LAST_STATUS}" "0" "a symlinked directory component is refused"
assert_contains "${LAST_OUTPUT}" "symlink in its path" "the refusal names the symlink component"
assert_no_file "${ROOT}/etc/nginx/sites-available/homepage.conf" "nothing is installed through the symlink"
assert_eq "$(stat -c '%a' "${SANDBOX}/outside-homepage")" "755" "the symlink target's mode is untouched"

# --- 17. A10: the single rumaq env file is gated on every pass --------------
reset_fixture
chmod 644 "${ROOT}/etc/rumaq/scraper.env"
run_apply
assert_ne "${LAST_STATUS}" "0" "a loose single env file is refused"
assert_contains "${LAST_OUTPUT}" "must be 0600" "the refusal names the mode"
assert_install_root_clean

reset_fixture
rm -f "${ROOT}/etc/rumaq/scraper.env"
run_apply
assert_ne "${LAST_STATUS}" "0" "a missing single env file is refused"
assert_contains "${LAST_OUTPUT}" "is missing" "the refusal names the missing file"
assert_install_root_clean

# The env validator runs on the declared env file, so a file that is not a
# KEY=value grammar is refused before it is sourced as root.
reset_fixture
printf 'this is not a setting\n' >>"${ROOT}/etc/rumaq/scraper.env"
run_apply
assert_ne "${LAST_STATUS}" "0" "a malformed env file is refused"
assert_contains "${LAST_OUTPUT}" "not a KEY=value setting" "the refusal names the env grammar"
assert_install_root_clean

# --- 18. A9: every contract the applier accepts, vps-deploy parses ---------
reset_fixture
run_apply
assert_status 0 "baseline applies for the shared-grammar check"
for app in homepage gunbatte rumaq kajianq autq autq-staging; do
    LAST_STATUS=0
    (
        export VPS_DEPLOY_FIXTURE=1
        export VPS_DEPLOY_ETC_DIR="${ROOT}/etc/vps/deploy"
        # shellcheck source=vps/bin/vps-deploy
        . "${REPO_UNDER_TEST}/vps/bin/vps-deploy"
        APP="${app}"
        load_config
    ) >"${SANDBOX}/load-${app}.log" 2>&1 || LAST_STATUS=$?
    if [ "${LAST_STATUS}" -eq 0 ]; then
        ok
    else
        bad "${app}: the applier installed a contract vps-deploy refuses: $(cat "${SANDBOX}/load-${app}.log")"
    fi
done

# The drift this test exists for: the applier used to accept a health_url
# contract with no health_retries and the helper refused it after the swap.
reset_fixture
sed -i '/^health_retries=/d' "${REPO}/homepage/deploy.conf"
commit_repo "drop health_retries"
run_apply
assert_ne "${LAST_STATUS}" "0" "the applier refuses a contract the helper would refuse"
assert_contains "${LAST_OUTPUT}" "missing health_retries" "the refusal names the drifted key"
assert_install_root_clean

# --- 19. A12: the artifact path is fixed and the message names it ----------
reset_fixture
sed -i 's|^artifact=.*|artifact=/srv/vps-incoming/homepage-extra.tar.gz|' "${REPO}/homepage/deploy.conf"
commit_repo "point the contract at another artifact"
run_apply
assert_ne "${LAST_STATUS}" "0" "a non-canonical artifact path is refused"
assert_contains "${LAST_OUTPUT}" \
    "artifact must be /srv/vps-incoming/homepage.tar.gz, not '/srv/vps-incoming/homepage-extra.tar.gz'" \
    "the refusal names the exact path the check enforces"
assert_install_root_clean

# --- 20. the homepage contract cannot grant a deploy identity write access --
# A1: the contract and its `dir` row are the two places a target's ownership is
# declared. `kajianq-deploy` is the frozen shared identity; if either value
# names it or keeps the 2775 setgid/group-write, the helper's "only writer"
# claim is false even though every file row installs correctly.
HOMEPAGE_CONF="${REPO_UNDER_TEST}/homepage/deploy.conf"
assert_eq "$(awk -F= '$1 == "target_owner" {print $2; exit}' "${HOMEPAGE_CONF}")" "root" \
    "homepage target owner is root, not the admin login"
assert_eq "$(awk -F= '$1 == "target_group" {print $2; exit}' "${HOMEPAGE_CONF}")" "root" \
    "homepage target group is root, not the shared deploy group"
homepage_mode="$(awk -F= '$1 == "target_mode" {print $2; exit}' "${HOMEPAGE_CONF}")"
assert_eq "${homepage_mode}" "755" "homepage target mode has no group write or setgid"
if [ "$((8#${homepage_mode} & 8#22))" -eq 0 ] && [ "$((8#${homepage_mode} & 8#2000))" -eq 0 ]; then
    ok
else
    bad "homepage target mode ${homepage_mode} still carries group write or setgid"
fi
assert_eq "$(awk -F'|' '$1 == "dir" && $2 == "/srv/homepage" {print $3"|"$4"|"$5}'     "${REPO_UNDER_TEST}/homepage/manifest")" "root|root|755" \
    "the homepage manifest's dir row matches the contract"
assert_not_contains "$(grep -E '^target_(owner|group|mode)=' "${HOMEPAGE_CONF}")" "kajianq-deploy" \
    "no homepage target directive names the shared deploy identity"

# --- 21. an existing 2775 target is converged, not silently skipped --------
# The first apply must change the live posture, not only create a missing path:
# `decide_dir_action` compares the declared mode and owner with stat, and
# `install_dirs` applies both on a difference. The fixture tree is owned by the
# test user, so the pre-set wrong owner is real (the row declares root:root)
# but cannot be chowned here; VPS_DIR_CHOWN records the call instead, so the
# suite pins the owner and the mode together.
reset_fixture

# Isolate the owner half: the mode already matches, so only the wrong owner can
# select modify on the production decision path (fixture=0). The same call with
# the actual fixture owner must stay unchanged, and fixture=1 keeps skipping the
# unappliable comparison.
chmod 755 "${ROOT}/srv/homepage"
owner_action="$(
    # shellcheck source=bin/lib.sh
    . "${REPO_UNDER_TEST}/bin/lib.sh"
    decide_dir_action "${ROOT}/srv/homepage" 755 root root 0
)"
assert_eq "${owner_action}" "modify" \
    "a mode-matching directory with a wrong owner is a modify"
self_action="$(
    # shellcheck source=bin/lib.sh
    . "${REPO_UNDER_TEST}/bin/lib.sh"
    decide_dir_action "${ROOT}/srv/homepage" 755 "$(id -un)" "$(id -gn)" 0
)"
assert_eq "${self_action}" "unchanged" \
    "a directory whose owner matches the row needs no metadata change"
fixture_action="$(
    # shellcheck source=bin/lib.sh
    . "${REPO_UNDER_TEST}/bin/lib.sh"
    decide_dir_action "${ROOT}/srv/homepage" 755 root root 1
)"
assert_eq "${fixture_action}" "unchanged" \
    "fixture mode skips the owner comparison it cannot apply"

chmod 2775 "${ROOT}/srv/homepage"
chown_log="${SANDBOX}/dir-chown.log"
: >"${chown_log}"
cat >"${SANDBOX}/record-dir-chown" <<'STUB'
#!/bin/sh
printf 'chown %s\n' "$*" >>"${VPS_DIR_CHOWN_LOG:?}"
STUB
chmod +x "${SANDBOX}/record-dir-chown"
VPS_DIR_CHOWN="${SANDBOX}/record-dir-chown" VPS_DIR_CHOWN_LOG="${chown_log}" run_apply
assert_status 0 "the first apply converges an existing 2775 homepage target"
assert_contains "${LAST_OUTPUT}" "converged directory: ${ROOT}/srv/homepage" \
    "the apply reports the target convergence"
assert_eq "$(stat -c '%a' "${ROOT}/srv/homepage")" "755" \
    "the existing 2775 homepage target becomes 755"
assert_contains "$(cat "${chown_log}")" "chown root:root ${ROOT}/srv/homepage" \
    "the convergence applies the declared owner and group"
case "$(stat -c '%A' "${ROOT}/srv/homepage")" in
    *s*) bad "the converged homepage target still has setgid" ;;
    *) ok ;;
esac

# --- 22. every contract's staging base is a declared root-only directory --
# A contract installs green while vps-deploy dies "staging_dir ... is missing"
# before it unpacks; the dir row is what creates the base, and the helper
# refuses one that is not root-owned and private. homepage shares the vps base;
# gunbatte's contract renders its staging path from the example env.
for app in homepage gunbatte rumaq kajianq autq autq-staging; do
    staging="$(awk -F= '$1 == "staging_dir" {print $2; exit}' "${REPO_UNDER_TEST}/${app}/deploy.conf")"
    if [ -z "${staging}" ]; then
        bad "${app}/deploy.conf has no staging_dir"
        continue
    fi
    case "${staging}" in
        __*__)
            var="${staging#__}"
            var="${var%__}"
            staging="$(awk -F= -v k="${var}" '$1 == k {print $2; exit}' \
                "${REPO_UNDER_TEST}/${app}/env/proxy.env.example")"
            ;;
    esac
    owner="${app}"
    [ "${staging}" = "/srv/vps-staging" ] && owner="vps"
    # autq-staging declares no dir rows (a hyphenated project name cannot
    # carry a namespace map); the autq manifest owns its staging base.
    [ "${app}" = "autq-staging" ] && owner="autq"
    assert_contains "$(cat "${REPO_UNDER_TEST}/${owner}/manifest")" \
        "dir|${staging}|root|root|700" \
        "${app}'s staging base ${staging} is a root:root 700 dir row in ${owner}/manifest"
done

# --- 23. the two AutQ instances share no service user and no state-root owner
# AutQ audit 2026-11-15 (systemd:staging-and-prod-units-share-user-autq): both
# units declared User=autq, so a staging compromise could read production's
# identity store. The regression clause pins the split at the source level: a
# future manifest or unit edit that converges the two back onto one uid or one
# owner fails here before it can ship.
prod_user="$(sed -n 's/^User=//p' "${REPO_UNDER_TEST}/autq/systemd/autq.service")"
staging_user="$(sed -n 's/^User=//p' "${REPO_UNDER_TEST}/autq-staging/systemd/autq-staging.service")"
assert_eq "${prod_user}" "autq" "the production unit runs as autq"
assert_eq "${staging_user}" "autq-staging" "the staging unit runs as autq-staging"
assert_ne "${prod_user}" "${staging_user}" \
    "the AutQ unit User= declarations are distinct (audit 2026-11-15)"
assert_contains "$(cat "${REPO_UNDER_TEST}/autq/manifest")" \
    "dir|/var/lib/autq|autq|autq|700" \
    "the production state-root row is owned by autq"
assert_contains "$(cat "${REPO_UNDER_TEST}/autq/manifest")" \
    "dir|/var/lib/autq-staging|autq-staging|autq-staging|700" \
    "the staging state-root row is owned by autq-staging"

finish
