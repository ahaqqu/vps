#!/usr/bin/env bash
# tests/logrotate.test.sh
#
# Invariant under test: a staged logrotate config is judged by logrotate without
# logrotate ever switching to the account its `su` directive names. The applier
# unit sets NoNewPrivileges=yes, which leaves the validator no CAP_SETUID, so a
# debug run over `su postgres postgres` used to fail on the euid switch before
# it read the rest of the file — the first bootstrap's failure. The fix has to
# keep the hardening: the directive is validated here (shape, and both names
# resolve with getent) and left out of the copy `--debug` reads, while the
# installed stanza keeps it.
#
# The traps this file exists to catch:
#   - a `su` inside postrotate is the script's own command, not a directive: a
#     scanner that rewrites it corrupts the script and rejects `su user -c cmd`
#     as malformed;
#   - a config without `su` must take the old path — the staged artifact
#     itself, and no account lookup at all;
#   - a "just neutralise everything" fix would silently pass every su line, so
#     the malformed and unknown-account cases assert their message, not only a
#     nonzero exit;
#   - the unit losing NoNewPrivileges=yes would make the debug run pass for the
#     wrong reason, so the hardening itself is asserted.
#
# logrotate is stubbed here for the same reason every other validator is: the
# suite asserts what the applier does with a parser's verdict, and the parser's
# own reading of these files is gated by tests/config-container.sh with the real
# binary. The helper that builds the neutralised copy is therefore unit-tested
# directly at the end of this file.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

POSTGRES="kajianq/logrotate/kajianq-postgres"

new_sandbox
BASE="${SANDBOX}"
case_dir() {
    SANDBOX="${BASE}/$1"
    mkdir -p "${SANDBOX}"
    STUB_LOG="${SANDBOX}/stub.log"
    LOG="${SANDBOX}/apply.log"
    SEEN="${SANDBOX}/seen"
    mkdir -p "${SEEN}"
    export STUB_LOG
    export STUB_LOGROTATE_SEEN="${SEEN}"
    make_stubs
    make_root
    make_env
    make_repo
}

# seen_config — the path logrotate was last handed for the postgres stanza.
seen_config() {
    awk '$1 == "logrotate" && $3 ~ /postgres/ { cfg = $3 } END { print cfg }' "${STUB_LOG}"
}

assert_nothing_installed() {
    local what="$1"
    assert_no_file "${ROOT}/etc/logrotate.d/kajianq-postgres"
    assert_no_file "${ROOT}/etc/logrotate.d/kajianq-proxy"
    assert_no_file "${ROOT}/etc/nginx/sites-available/kajianq.conf"
    assert_no_file "${ROOT}/var/lib/vps/applied"
}

# --- the directive the first bootstrap died on ------------------------------
case_dir valid
run_apply
assert_status 0 "the shipped su postgres postgres validates under the fixture suite"
assert_contains "$(cat "${STUB_LOG}")" "getent passwd postgres" \
    "the su user is resolved against the box's accounts"
assert_contains "$(cat "${STUB_LOG}")" "getent group postgres" \
    "the su group is resolved against the box's accounts"

cfg="$(seen_config)"
assert_ne "${cfg}" "" "the postgres stanza reached logrotate"
expected="${SANDBOX}/expected-neutral"
sed 's/^\([[:space:]]*su postgres postgres\)$/#\1/' "${REPO}/${POSTGRES}" >"${expected}"
assert_file_eq "${SEEN}/$(basename "${cfg}")" "${expected}" \
    "logrotate --debug reads the config with the su directive commented out, line for line"
installed="$(cat "${ROOT}/etc/logrotate.d/kajianq-postgres")"
assert_contains "${installed}" $'\n    su postgres postgres\n' \
    "the installed stanza keeps the live su directive"
assert_not_contains "${installed}" "#    su postgres postgres" \
    "the installed stanza is not the neutralised copy"

# --- an account the box does not have --------------------------------------
case_dir unknown-user
sed -i 's/^    su postgres postgres$/    su vps-no-such-user postgres/' "${REPO}/${POSTGRES}"
commit_repo "su names an account the box does not have"
su_line="$(grep -n '^[[:space:]]*su ' "${REPO}/${POSTGRES}" | cut -d: -f1)"
run_apply
assert_ne "${LAST_STATUS}" "0" "an unknown su user refuses the apply"
assert_contains "${LAST_OUTPUT}" "${POSTGRES}: line ${su_line}: su names unknown user \"vps-no-such-user\"" \
    "the refusal names the label, the line and the unknown user"
assert_contains "${LAST_OUTPUT}" "su vps-no-such-user postgres" \
    "the refusal quotes the offending su line"
assert_nothing_installed "unknown su user"

case_dir unknown-group
sed -i 's/^    su postgres postgres$/    su postgres vps-no-such-group/' "${REPO}/${POSTGRES}"
commit_repo "su names a group the box does not have"
su_line="$(grep -n '^[[:space:]]*su ' "${REPO}/${POSTGRES}" | cut -d: -f1)"
run_apply
assert_ne "${LAST_STATUS}" "0" "an unknown su group refuses the apply"
assert_contains "${LAST_OUTPUT}" "${POSTGRES}: line ${su_line}: su names unknown group \"vps-no-such-group\"" \
    "the refusal names the label, the line and the unknown group"
assert_contains "${LAST_OUTPUT}" "su postgres vps-no-such-group" \
    "the refusal quotes the offending su line"
assert_nothing_installed "unknown su group"

# --- a shape no account lookup can rescue ----------------------------------
# One name, three names, and a name that is an option to getent: logrotate
# would refuse all three, and neutralising the line must not wave them through.
case_dir malformed
for bad in 'su postgres' 'su postgres postgres extra' 'su -x postgres'; do
    sed -i "s/^[[:space:]]*su .*$/    ${bad}/" "${REPO}/${POSTGRES}"
    commit_repo "malformed su: ${bad}"
    run_apply
    assert_ne "${LAST_STATUS}" "0" "a malformed su directive refuses the apply: ${bad}"
    assert_contains "${LAST_OUTPUT}" 'su line is not "su <user> <group>"' \
        "the refusal names the shape rule: ${bad}"
    assert_contains "${LAST_OUTPUT}" "${bad}" "the refusal quotes the offending line: ${bad}"
    assert_nothing_installed "malformed su: ${bad}"
done

# --- no su directive takes the old path ------------------------------------
case_dir no-su
sed -i '/^[[:space:]]*su /d' "${REPO}/${POSTGRES}"
commit_repo "drop the su directive"
run_apply --check
assert_status 0 "a config without su still validates"
assert_eq "$(grep -c '^getent ' "${STUB_LOG}" || true)" "0" \
    "no account is resolved when the config has no su directive"
cfg="$(seen_config)"
assert_file_eq "${SEEN}/$(basename "${cfg}")" "${REPO}/${POSTGRES}" \
    "logrotate --debug reads the staged artifact itself when there is no su directive"

# --- a su inside a script block is the script's own command ----------------
case_dir script-block
sed -i 's/^}$/    postrotate\n        su postgres -c true\n    endscript\n}/' "${REPO}/${POSTGRES}"
commit_repo "the postgres stanza's postrotate runs su itself"
run_apply --check
assert_status 0 "a su inside postrotate is not a directive to validate"
cfg="$(seen_config)"
expected="${SANDBOX}/expected-script"
sed 's/^\([[:space:]]*su postgres postgres\)$/#\1/' "${REPO}/${POSTGRES}" >"${expected}"
assert_file_eq "${SEEN}/$(basename "${cfg}")" "${expected}" \
    "only the directive is commented out; the script's own su line is copied verbatim"

# --- the helper itself -----------------------------------------------------
# The neutralised run cannot be exercised with the real binary here (it is not
# installed, and the EPERM needs the unit's sandbox), so the copy it produces is
# pinned directly: which lines are directives, that the line count survives, and
# that a script block is not rewritten.
helper_dir="${SANDBOX}/helper_dir"
mkdir -p "${helper_dir}"
cat >"${helper_dir}/config" <<'CONF'
su root postgres
/var/log/fixture/*.log {
    daily
    su postgres postgres
    postrotate
        su postgres -c true
    endscript
    # su ignored ignored
}
CONF
records="$(
    # shellcheck source=bin/lib.sh
    . "${REPO_UNDER_TEST}/bin/lib.sh"
    logrotate_neutralize_su "${helper_dir}/config" "${helper_dir}/copy"
)"
assert_eq "${records}" "$(awk 'NR == 1 || NR == 4 { print NR " " $0 }' "${helper_dir}/config")" \
    "the helper reports each su directive outside a script block, with its line number"
assert_eq "$(printf '%s\n' "${records}" | wc -l | tr -d ' ')" "2" \
    "a commented su and a script su are not reported"
assert_eq "$(wc -l <"${helper_dir}/copy" | tr -d ' ')" "$(wc -l <"${helper_dir}/config" | tr -d ' ')" \
    "the copy keeps the line count, so a record's number is the directive's line"
assert_contains "$(cat "${helper_dir}/copy")" '#su root postgres' "a top-level su is commented out"
assert_contains "$(cat "${helper_dir}/copy")" '#    su postgres postgres' "an indented su is commented out"
assert_contains "$(cat "${helper_dir}/copy")" '        su postgres -c true' \
    "the postrotate script line is copied verbatim"
assert_not_contains "$(cat "${helper_dir}/copy")" '#        su postgres -c true' \
    "the postrotate script line is not treated as a directive"
assert_contains "$(cat "${helper_dir}/copy")" '# su ignored ignored' "an already-commented line is left alone"
assert_not_contains "$(cat "${helper_dir}/copy")" '## su ignored ignored' \
    "an already-commented line is not commented twice"
assert_eq "$(stat -c '%a' "${helper_dir}/copy")" "600" \
    "the copy is mode 0600, which a root logrotate reads without a mode warning"

# --- the hardening this fix must not trade away ----------------------------
# Removing NoNewPrivileges=yes is the change the issue rules out: it would make
# the debug run pass by giving the applier back a capability it does not need.
assert_contains "$(cat "${REPO_UNDER_TEST}/vps/systemd/vps-apply.service")" $'\nNoNewPrivileges=yes\n' \
    "the applier unit keeps NoNewPrivileges=yes"

finish
