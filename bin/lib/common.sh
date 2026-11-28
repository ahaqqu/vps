#!/usr/bin/env bash
# bin/lib/common.sh — constants, logging and the small shared checks used by
# every applier mode. Sourced by bin/lib.sh; never executed on its own.

# shellcheck shell=bash

VPS_PROTECTED_BRANCH="${VPS_PROTECTED_BRANCH:-main}"
# The forge slug the branch-protection probe and the runbook name.
VPS_REPO_SLUG="${VPS_REPO_SLUG:-ahaqqu/vps}"
# Read by bin/apply and bin/bootstrap.
# shellcheck disable=SC2034
VPS_STATE_DIR_NAME="var/lib/vps"

# The systemd parse-defect patterns. bin/apply promotes them to failures and
# tests/verify-units.sh judges the same class in CI; defining the list once is
# what keeps the two gates from drifting apart.
# shellcheck disable=SC2034  # sourced by bin/apply and tests/verify-units.sh
SYSTEMD_DEFECT_RE='failed to parse|unknown (key|lvalue|section)|invalid (section|setting)|refusing|not a valid|failed to load'
# Unit dependencies that legitimately do not exist yet when a candidate is
# validated before its transaction is installed. The applier verifies each unit
# in an isolated root holding only that file, so a sibling the same transaction
# installs is not there yet either. Anything else is a real typo.
# shellcheck disable=SC2034
SYSTEMD_UNIT_ALLOWLIST="postgresql.service rumaq-migrate.service"
# Executables that live on the host but not inside the validator's isolated
# root. A destination the same transaction installs is tolerated separately, and
# so is an executable a project manifest names in `deploy_exec`; a path in none
# of those is a typo and fails validation.
# shellcheck disable=SC2034
SYSTEMD_EXEC_ALLOWLIST="/usr/bin/bun /usr/bin/flock /usr/bin/curl"

# require_root — the applier and the one-time bootstrap both write /etc and
# talk to systemctl; a fixture root (--root) is the only exception.
require_root() {
    [ "$(id -u)" -eq 0 ] ||
        die "must run as root: it writes /etc, /usr/local/sbin, and enables units"
}

log() { printf 'vps: %s\n' "$*"; }
warn() { printf 'vps: WARNING: %s\n' "$*" >&2; }
die() {
    printf 'vps: ERROR: %s\n' "$*" >&2
    exit 1
}

# chmod_exact <mode> <path> — set the mode exactly, clearing setuid and setgid.
#
# GNU chmod keeps a directory's setuid/setgid bits when it is given a three- or
# four-digit mode; only a five-digit mode is explicit. A `dir` row is
# metadata-converging, so `chmod 755` on the legacy 2775 /srv/homepage would
# leave 2755 and the declared posture would still be group-writable. The
# applier and its rollback use this for every directory mode; a regular file is
# unaffected by the difference.
chmod_exact() {
    local mode="$1" path="$2"
    [ -n "${mode}" ] || die "chmod_exact: missing mode for ${path}"
    case "${mode}" in
        *[!0-7]*) die "chmod_exact: invalid mode ${mode}" ;;
    esac
    while [ "${#mode}" -lt 5 ]; do
        mode="0${mode}"
    done
    [ "${#mode}" -le 5 ] || die "chmod_exact: invalid mode ${mode}"
    chmod "${mode}" "${path}"
}

# check_env_permissions <file> <fixture>
#
# The env file is sourced as root by bin/apply, so it must be root-owned and
# unreadable by group/other before it is sourced: a writable file would let any
# local account inject commands that run as root. Fixture mode (a throwaway
# --root tree) skips the owner check because the test tree cannot be root-owned;
# the mode check still applies.
check_env_permissions() {
    local file="$1" fixture="$2" owner mode
    [ -f "${file}" ] || die "env file ${file} is missing"
    owner="$(stat -c '%U:%G' "${file}")"
    mode="$(stat -c '%a' "${file}")"
    if [ "${fixture}" -eq 0 ] && [ "${owner}" != "root:root" ]; then
        die "env file ${file} is owned by ${owner} — must be root:root before it is sourced"
    fi
    # `8#` is load-bearing: stat prints 600 without a leading zero, and bash's
    # `0#` form rejects a leading 6 — inside `[ ]` that error is a false
    # condition, exactly the fail-open this check exists to prevent.
    if [ "$((8#${mode} & 077))" -ne 0 ] || [ "$((8#${mode} & 07000))" -ne 0 ]; then
        die "env file ${file} is mode ${mode} — must be 0600 or tighter"
    fi
}

# redact_values <text> — substitute every render value with [redacted].
#
# Validator output can quote the candidate line (nginx and visudo name the
# file, and some tools echo the offending statement). Those values are root-only
# today, and a future secret-bearing render must not be able to print itself
# into the journal through an error path.
redact_values() {
    local text="$1" project var value
    for project in "${MANIFEST_PROJECTS[@]}"; do
        for var in ${REQUIRES[${project}]:-}; do
            value="${!var-}"
            [ -n "${value}" ] || continue
            text="${text//"${value}"/[redacted]}"
        done
    done
    printf '%s' "${text}"
}
