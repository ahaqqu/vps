#!/usr/bin/env bash
# tests/logrotate.test.sh
#
# Invariant under test: a staged logrotate config is judged by logrotate without
# logrotate ever switching to the account its `su` directive names. The applier
# unit sets NoNewPrivileges=yes, which leaves the validator no CAP_SETUID, so a
# debug run over `su postgres postgres` used to fail on the euid switch before it
# read the rest of the file — the first bootstrap's failure. The fix has to keep
# the hardening: the directive is validated here (shape, and both names resolve
# with getent) and rewritten to a `su root root` no-op in the copy `--debug`
# reads, while the installed stanza keeps the original line.
#
# Why the copy keeps a `su` directive instead of losing it: the directive sets
# logrotate's LOG_FLAG_SU, and that flag is what suppresses the parent-directory
# check when the log directory is group-writable but not root's (Debian ships
# /var/log/postgresql as 1775 root:postgres). A commented-out copy fails on the
# box even as full root, so the tests pin the rewritten shape, and
# tests/config-container.sh pins the same thing against the real binary in that
# real directory state.
#
# The traps this file exists to catch:
#   - a `su` inside postrotate/preremove is the script's own command, not a
#     directive: a scanner that rewrites it corrupts the script and rejects
#     `su user -c cmd` as malformed;
#   - a config without `su` must take the old path — the staged artifact itself,
#     and no account lookup at all;
#   - a "just neutralise everything" fix would silently pass every su line, so
#     the malformed and unknown-account cases assert their message, not only a
#     nonzero exit;
#   - the unit losing NoNewPrivileges=yes would make the debug run pass for the
#     wrong reason, so the hardening itself is asserted.
#
# logrotate is stubbed here for the same reason every other validator is: the
# suite asserts what the applier does with a parser's verdict, and the parser's
# own reading of these files is gated by tests/config-container.sh with the real
# binary. The helper that builds the copy is therefore unit-tested directly at
# the end of this file.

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

# assert_no_file_named <path> <shape> — a leak names the case that leaked.
assert_no_file_named() {
    local path="$1" what="$2"
    if [ -e "${path}" ]; then bad "${what}: unexpected path exists: ${path}"; else ok; fi
}

assert_nothing_installed() {
    local what="$1"
    assert_no_file_named "${ROOT}/etc/logrotate.d/kajianq-postgres" "${what}"
    assert_no_file_named "${ROOT}/etc/logrotate.d/kajianq-proxy" "${what}"
    assert_no_file_named "${ROOT}/etc/nginx/sites-available/kajianq.conf" "${what}"
    assert_no_file_named "${ROOT}/var/lib/vps/applied" "${what}"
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
sed 's/^\([[:space:]]*\)su postgres postgres$/\1su root root/' "${REPO}/${POSTGRES}" >"${expected}"
assert_file_eq "${SEEN}/$(basename "${cfg}")" "${expected}" \
    "logrotate --debug reads a copy whose su directive is a root-to-root no-op, line for line"
installed="$(cat "${ROOT}/etc/logrotate.d/kajianq-postgres")"
assert_contains "${installed}" $'\n    su postgres postgres\n' \
    "the installed stanza keeps the live su directive"
assert_not_contains "${installed}" "su root root" \
    "the installed stanza is not the rewritten copy"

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
# would refuse all three, and rewriting the line must not wave them through.
case_dir malformed
for bad_su in 'su postgres' 'su postgres postgres extra' 'su -x postgres'; do
    sed -i "s/^[[:space:]]*su .*$/    ${bad_su}/" "${REPO}/${POSTGRES}"
    commit_repo "malformed su: ${bad_su}"
    run_apply
    assert_ne "${LAST_STATUS}" "0" "a malformed su directive refuses the apply: ${bad_su}"
    assert_contains "${LAST_OUTPUT}" 'su line is not "su <user> <group>"' \
        "the refusal names the shape rule: ${bad_su}"
    assert_contains "${LAST_OUTPUT}" "${bad_su}" "the refusal quotes the offending line: ${bad_su}"
    assert_nothing_installed "malformed su: ${bad_su}"
done

# --- an id instead of a name: logrotate and getent both resolve it ---------
case_dir numeric-id
sed -i 's/^    su postgres postgres$/    su 999 999/' "${REPO}/${POSTGRES}"
commit_repo "su names the accounts by id"
run_apply --check
assert_status 0 "a su directive naming accounts by id validates"
assert_contains "$(cat "${STUB_LOG}")" "getent passwd 999" "the user id is resolved on the box"
assert_contains "$(cat "${STUB_LOG}")" "getent group 999" "the group id is resolved on the box"
cfg="$(seen_config)"
expected="${SANDBOX}/expected-id"
sed 's/^\([[:space:]]*\)su 999 999$/\1su root root/' "${REPO}/${POSTGRES}" >"${expected}"
assert_file_eq "${SEEN}/$(basename "${cfg}")" "${expected}" \
    "an id directive is rewritten to the same root-to-root no-op"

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
# postrotate and preremove both: the second is what a partial enumeration of the
# script directives misses, and it would reject `su user -c cmd` as malformed.
case_dir script-block
sed -i 's/^}$/    postrotate\n        su postgres -c true\n    endscript\n    preremove\n        su postgres -c true\n    endscript\n}/' \
    "${REPO}/${POSTGRES}"
commit_repo "the postgres stanza runs su itself in postrotate and preremove"
run_apply --check
assert_status 0 "a su inside postrotate or preremove is not a directive to validate"
cfg="$(seen_config)"
expected="${SANDBOX}/expected-script"
sed 's/^\([[:space:]]*\)su postgres postgres$/\1su root root/' "${REPO}/${POSTGRES}" >"${expected}"
assert_file_eq "${SEEN}/$(basename "${cfg}")" "${expected}" \
    "only the directive is rewritten; the script's own su lines are copied verbatim"

# --- the helper itself -----------------------------------------------------
# The real binary cannot run here (logrotate is not installed, and the refusal
# needs the unit's capability set), so the copy the helper produces is pinned
# directly: which lines are directives, what the rewrite keeps, and the count the
# caller reads.
helper_dir="${SANDBOX}/helper"
mkdir -p "${helper_dir}"
cat >"${helper_dir}/config" <<'CONF'
su root postgres
/var/log/fixture/*.log {
    daily
    su postgres postgres
    postrotate
        su postgres -c true
    endscript
    preremove
        su postgres -c true
    endscript
    # su ignored ignored
}
CONF
helper_count="$(
    # shellcheck source=bin/lib.sh
    . "${REPO_UNDER_TEST}/bin/lib.sh"
    logrotate_neutralize_su "${helper_dir}/config" "${helper_dir}/copy" "unit/fixture"
    printf '%s' "${LOG_ROTATE_SU_DIRECTIVES}"
)"
assert_eq "${helper_count}" "2" \
    "the helper reports the two su directives it rewrote, and neither script block"
assert_eq "$(sed -n '1p' "${helper_dir}/copy")" "su root root" \
    "a top-level su directive becomes a root-to-root no-op"
assert_eq "$(sed -n '4p' "${helper_dir}/copy")" "    su root root" \
    "an indented su directive keeps its indentation"
assert_eq "$(sed -n '6p' "${helper_dir}/copy")" "        su postgres -c true" \
    "the postrotate script line is copied verbatim"
assert_eq "$(sed -n '9p' "${helper_dir}/copy")" "        su postgres -c true" \
    "the preremove script line is copied verbatim"
assert_eq "$(sed -n '11p' "${helper_dir}/copy")" "    # su ignored ignored" \
    "an already-commented su is left alone"
assert_eq "$(wc -l <"${helper_dir}/copy" | tr -d ' ')" "$(wc -l <"${helper_dir}/config" | tr -d ' ')" \
    "the copy keeps the line count, so a message quotes the directive's own line"
assert_eq "$(stat -c '%a' "${helper_dir}/copy")" "600" \
    "the copy is mode 0600, which a root logrotate reads without a mode warning"

# --- the hardening this fix must not trade away ----------------------------
# Removing NoNewPrivileges=yes is the change the issue rules out: it would make
# the debug run pass by giving the applier back a capability it does not need.
assert_contains "$(cat "${REPO_UNDER_TEST}/vps/systemd/vps-apply.service")" $'\nNoNewPrivileges=yes\n' \
    "the applier unit keeps NoNewPrivileges=yes"

finish
