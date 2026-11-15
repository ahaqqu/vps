#!/usr/bin/env bash
# bin/lib/systemd.sh — the systemd unit validation rules.
#
# bin/apply validates a candidate unit before its transaction is installed, and
# tests/verify-units.sh validates the same files in CI. Both must judge
# `systemd-analyze verify` identically, or a unit can be CI-green and box-red:
# a malformed directive is always a failure, and the two "not there yet"
# classes — a command a later install provides, and a unit dependency outside
# this transaction — are tolerated only through an explicit allowlist, a
# declared destination, or a manifest's `deploy_exec`. Keeping the verdict in
# one place is what stops the two gates from drifting apart.
#
# Sourced by bin/lib.sh; never executed on its own.

# shellcheck shell=bash

# seed_systemd_root <root> — stub the standard targets systemd assumes, so
# verifying in an empty root judges this file rather than failing every unit
# with "Unit sysinit.target not found". The stubs are inert descriptions; a real
# dependency (postgresql.service) stays the allowlist's business.
seed_systemd_root() {
    local root="$1" unit
    for unit in sysinit.target basic.target multi-user.target network.target \
        network-online.target time-sync.target remote-fs.target local-fs.target \
        local-fs-pre.target \
        swap.target shutdown.target umount.target sockets.target timers.target \
        paths.target slices.target cryptsetup.target integritysetup.target \
        veritysetup.target getty.target rescue.target emergency.target; do
        printf '[Unit]\nDescription=verification stub for an isolated root\n' \
            >"${root}/etc/systemd/system/${unit}"
    done
}

# systemd_output_is_defective <output> — the tool reported a malformed
# directive. Some systemd versions print the parse error as a warning and still
# exit 0, so the text is promoted to a failure instead of trusting the status.
systemd_output_is_defective() {
    printf '%s' "$1" | grep -qiE "${SYSTEMD_DEFECT_RE}"
}

# systemd_exec_tolerated <cmd> — a command the tool reported as "not
# executable" is a forward reference, not a typo, when it is:
#   - a host binary in SYSTEMD_EXEC_ALLOWLIST (it exists on the box but not
#     inside the isolated root),
#   - a destination this transaction installs (ART_RESOLVED_DST), or
#   - an executable a project manifest declares its own deploy ships
#     (DEPLOY_EXECS), so the path is reviewed rather than guessed.
# The caller owns TARGET_ROOT and the ART_* model from parse_manifests.
systemd_exec_tolerated() {
    local cmd="$1" i exec
    case " ${SYSTEMD_EXEC_ALLOWLIST} " in
        *" ${cmd} "*) return 0 ;;
    esac
    for i in $(seq 0 $((ART_COUNT - 1))); do
        [ "${ART_SKIP[i]}" -eq 0 ] || continue
        [ "${ART_RESOLVED_DST[i]}" = "${TARGET_ROOT}${cmd}" ] && return 0
    done
    for exec in "${DEPLOY_EXECS[@]}"; do
        [ "${cmd}" = "${exec}" ] && return 0
        [ "${cmd}" = "${TARGET_ROOT}${exec}" ] && return 0
    done
    return 1
}

# systemd_unit_tolerated <unit> — a dependency that legitimately does not exist
# yet when a candidate is validated before its transaction is installed.
systemd_unit_tolerated() {
    local unit="$1"
    case " ${SYSTEMD_UNIT_ALLOWLIST} " in
        *" ${unit} "*) return 0 ;;
    esac
    return 1
}

# systemd_tolerance_root <root> — point the tolerance model at a transaction
# root: every destination the parsed manifests declare resolves under it and
# none is skipped. bin/apply sets the same model from its staging pass; a
# consumer that validates against a fixture root (tests/verify-units.sh) uses
# this so the tolerated destinations are the ones the gate is judging.
systemd_tolerance_root() {
    local root="$1" i
    TARGET_ROOT="${root}"
    ART_SKIP=()
    ART_RESOLVED_DST=()
    for i in $(seq 0 $((ART_COUNT - 1))); do
        ART_SKIP[i]=0
        ART_RESOLVED_DST[i]="${root}${ART_DST[i]}"
    done
}

# systemd_residual_defects <output> — print every line the tolerance rules do
# not explain, one per line. Empty output means the only reason the tool
# exited nonzero was an allowed forward reference (a command a later install
# provides, or an allowlisted unit dependency); a caller then treats a nonzero
# status as clean and any residual line as a real error.
systemd_residual_defects() {
    local output="$1" line cmd unit
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        case "${line}" in
            *"Command "*" is not executable"*)
                cmd="${line#*Command }"
                cmd="${cmd%% is not executable*}"
                systemd_exec_tolerated "${cmd}" && continue
                ;;
            *"Unit "*" not found"*)
                unit="${line#*Unit }"
                unit="${unit%% not found*}"
                systemd_unit_tolerated "${unit}" && continue
                ;;
        esac
        printf '%s\n' "${line}"
    done <<<"${output}"
}
