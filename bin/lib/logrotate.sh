#!/usr/bin/env bash
# bin/lib/logrotate.sh — reading a logrotate config without letting it act on
# the host. Sourced by bin/lib.sh; never executed on its own.

# shellcheck shell=bash

# logrotate_neutralize_su <config> <out>
#
# Write <config> to <out> with every `su` directive commented out, and print one
# "<line-number> <directive>" record per neutralised line. The copy keeps the
# line count, so a record's number is the directive's own line number and the
# record quotes the line as written.
#
# `su` is not a parse-only directive: logrotate switches euid and egid to the
# named account while it walks a log set, even under --debug, so a validator
# that cannot setuid judges the switch instead of the config. Commenting the
# directive out keeps that switch from happening; the caller validates the
# directive itself, because a copy without it says nothing about it. Nothing
# here is executed or evaluated: lines are read and re-written.
#
# A `su` inside postrotate/prerotate/firstaction/lastaction is the script's own
# command, not a directive, so those blocks are copied untouched and not
# reported.
logrotate_neutralize_su() {
    local config="$1" out="$2" line lineno=0 in_script=0
    if [ -z "${config}" ] || [ -z "${out}" ]; then
        die "logrotate_neutralize_su: a config and an output path are required"
    fi
    # A config that cannot be read must not read as one without `su` directives.
    [ -f "${config}" ] || die "cannot read ${config}"
    : >"${out}" || die "cannot write ${out}"
    while IFS= read -r line || [ -n "${line}" ]; do
        lineno=$((lineno + 1))
        if [ "${in_script}" -eq 1 ]; then
            if [[ "${line}" =~ ^[[:space:]]*endscript([[:space:]]|$) ]]; then
                in_script=0
            fi
        elif [[ "${line}" =~ ^[[:space:]]*(postrotate|prerotate|firstaction|lastaction)([[:space:]]|$) ]]; then
            in_script=1
        elif [[ "${line}" =~ ^[[:space:]]*su([[:space:]]|$) ]]; then
            printf '%s %s\n' "${lineno}" "${line}"
            printf '#%s\n' "${line}" >>"${out}"
            continue
        fi
        printf '%s\n' "${line}" >>"${out}"
    done <"${config}"
    chmod 0600 "${out}" || die "cannot restrict ${out}"
}

# logrotate_su_name_ok <name> — whether getent can resolve a `su` name as a name
# rather than as something else it accepts.
#
# logrotate resolves a user or group with getpwnam/getgrnam (an id is accepted
# too, so digits are left to getent, which resolves an id the same way). An
# empty name, one that starts with a dash — getent would read it as an option —
# and one containing ':' — the NSS field separator, not part of a name — cannot
# name an account.
logrotate_su_name_ok() {
    case "$1" in
        '' | -* | *:*) return 1 ;;
    esac
    return 0
}
