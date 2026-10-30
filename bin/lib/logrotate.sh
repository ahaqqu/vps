#!/usr/bin/env bash
# bin/lib/logrotate.sh — reading a logrotate config without letting it act on
# the host. Sourced by bin/lib.sh; never executed on its own.

# shellcheck shell=bash

# LOG_ROTATE_SU_DIRECTIVES — how many `su` directives the last
# logrotate_neutralize_su call rewrote. The caller reads it to decide whether
# the copy it just wrote is what logrotate must read.
# shellcheck disable=SC2034  # read by bin/apply
LOG_ROTATE_SU_DIRECTIVES=0

# logrotate_su_name_ok <name> — whether getent can resolve a `su` name as a name
# rather than as something else it accepts.
#
# logrotate resolves a user or group by name and accepts no quoting: 3.21 on
# Debian 12 rejects `su "postgres" postgres` with unknown user '"postgres"'. An
# empty name, one that starts with a dash — getent would read it as an option —
# and one containing ':' — the NSS field separator, not part of a name — cannot
# name an account. An id is passed through: logrotate resolves one too, and
# getent resolves an existing id the same way.
logrotate_su_name_ok() {
    case "$1" in
        '' | -* | *:*) return 1 ;;
    esac
    return 0
}

# logrotate_validate_su <line> <label> <line-number> — refuse a `su` directive
# logrotate could not act on: not exactly "su <user> <group>", or a name the box
# has no account for. The directive is quoted back as written, and the message is
# redacted like every other validator's.
logrotate_validate_su() {
    local line="$1" label="$2" lineno="$3" user group
    local -a words
    read -r -a words <<<"${line}" || true
    if [ "${#words[@]}" -ne 3 ] || [ "${words[0]:-}" != "su" ] ||
        ! logrotate_su_name_ok "${words[1]:-}" ||
        ! logrotate_su_name_ok "${words[2]:-}"; then
        die "$(redact_values "${label}: line ${lineno}: su line is not \"su <user> <group>\": ${line}")"
    fi
    user="${words[1]}"
    group="${words[2]}"
    command -v getent >/dev/null 2>&1 ||
        die "${label}: getent is not installed, so the su directives cannot be validated"
    getent passwd "${user}" >/dev/null ||
        die "$(redact_values "${label}: line ${lineno}: su names unknown user \"${user}\": ${line}")"
    getent group "${group}" >/dev/null ||
        die "$(redact_values "${label}: line ${lineno}: su names unknown group \"${group}\": ${line}")"
}

# logrotate_neutralize_su <config> <out> <label>
#
# Write <config> to <out> with every `su` directive rewritten to `su root root`,
# validating each original directive first, and set LOG_ROTATE_SU_DIRECTIVES to
# the number rewritten. The line count is preserved, so a message quotes the
# directive's own line number.
#
# Why rewrite rather than comment out: logrotate sets LOG_FLAG_SU from the
# directive, and that flag is what stops it refusing a log file whose directory
# is writable by a group other than root — the parent-directory check only runs
# when the flag is clear. Debian's /var/log/postgresql is 1775 root:postgres, so
# a copy without the directive fails with "parent directory has insecure
# permissions" even for a root logrotate holding every capability. Keeping the
# directive keeps the flag, and `su root root` makes the identity switch a no-op:
# the applier already runs as euid 0 / egid 0, and logrotate returns before
# setegid/seteuid when the target is the current identity. No CAP_SETUID or
# CAP_SETGID is involved, which is what the unit's NoNewPrivileges=yes denies.
#
# Why the directive is validated here rather than from the copy: the copy no
# longer says which account the stanza asks for, so the shape and the accounts
# are checked against the original line before it is rewritten. The validation
# runs in this function, not inside a command substitution, so a refusal is one
# message from one place.
#
# A `su` inside postrotate/prerotate/preremove/firstaction/lastaction is the
# script's own command, not a directive: those blocks are copied untouched.
# Nothing here is executed or evaluated: lines are read and re-written.
logrotate_neutralize_su() {
    local config="$1" out="$2" label="${3:-$1}" line lineno=0 in_script=0
    if [ -z "${config}" ] || [ -z "${out}" ]; then
        die "logrotate_neutralize_su: a config and an output path are required"
    fi
    # A config that cannot be read must not read as one without `su` directives.
    [ -f "${config}" ] || die "${label}: cannot read ${config}"
    : >"${out}" || die "${label}: cannot write ${out}"
    LOG_ROTATE_SU_DIRECTIVES=0
    while IFS= read -r line || [ -n "${line}" ]; do
        lineno=$((lineno + 1))
        if [ "${in_script}" -eq 1 ]; then
            if [[ "${line}" =~ ^[[:space:]]*endscript([[:space:]]|$) ]]; then
                in_script=0
            fi
        elif [[ "${line}" =~ ^[[:space:]]*(postrotate|prerotate|preremove|firstaction|lastaction)([[:space:]]|$) ]]; then
            in_script=1
        elif [[ "${line}" =~ ^[[:space:]]*su([[:space:]]|$) ]]; then
            logrotate_validate_su "${line}" "${label}" "${lineno}"
            # Only the leading whitespace survives: the account pair is replaced,
            # never merged into.
            [[ "${line}" =~ ^([[:space:]]*) ]]
            printf '%s\n' "${BASH_REMATCH[1]}su root root" >>"${out}"
            LOG_ROTATE_SU_DIRECTIVES=$((LOG_ROTATE_SU_DIRECTIVES + 1))
            continue
        fi
        printf '%s\n' "${line}" >>"${out}"
    done <"${config}"
    chmod 0600 "${out}" || die "${label}: cannot restrict ${out}"
}
