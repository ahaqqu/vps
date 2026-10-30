#!/usr/bin/env bash
# vps/lib/vps-deploy-config.sh — the one grammar for `/etc/vps/deploy/<app>.conf`.
#
# Sourced by bin/lib.sh (the applier validates a candidate contract before it
# installs it) and by vps/bin/vps-deploy (the helper reads the installed file at
# deploy time). The same function decides both, so a contract the applier
# accepts cannot be one the helper refuses: the drift that let a missing
# `health_retries` install green and fail after the swap is structurally gone.
#
# The parser only validates; it writes the accepted values into the global
# associative array DEPLOY_CFG, keyed by directive. Callers copy the keys they
# need (bin/apply ignores them, vps-deploy maps them onto CFG_*). `die` must be
# defined by the caller.
#
# Deploy destinations are host trees, never /etc: the helper writes the target,
# staging and previous slot and nothing else. That denylist lives here so both
# sides enforce the same one.
#
# shellcheck shell=bash

# The complete directive set. Adding a key here is a contract change: both
# readers accept it and the manifests that install contracts must declare it.
VPS_DEPLOY_KEYS="app kind service_user target_dir staging_dir artifact upload_user units health_url health_unit health_host health_retries preserve publish target_owner target_group target_mode max_bytes max_unpacked_bytes"

valid_deploy_key() {
    case " ${VPS_DEPLOY_KEYS} " in
        *" $1 "*) return 0 ;;
    esac
    return 1
}

valid_name() {
    case "$1" in
        '' | [!a-z_]* | *[!a-z0-9_-]*) return 1 ;;
    esac
    return 0
}

valid_absolute_path() {
    case "$1" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$1" in
        *$'\n'* | *'|'* | *' '*) return 1 ;;
        *'/../'* | */.. | ../* | ./* | .. | *'/./'* | *'/.' | *'//'*) return 1 ;;
    esac
    return 0
}

valid_relative_path() {
    case "$1" in
        /* | '' | *$'\n'* | *'|'* | *' '*) return 1 ;;
        *'/../'* | */.. | ../* | ./* | .. | *'/./'* | *'/.' | *'//'*) return 1 ;;
    esac
    return 0
}

# A mode is what `stat -c %a` prints — no leading zero — because that is what
# the unchanged check compares an installed file against.
valid_mode() {
    case "$1" in
        0 | [1-7] | [1-7][0-7] | [1-7][0-7][0-7] | [1-7][0-7][0-7][0-7]) return 0 ;;
        *) return 1 ;;
    esac
}

# A systemd unit name, never a path. health_unit is executed by the root helper
# without a shell, so a value that could name a file is refused here.
valid_unit_name() {
    case "$1" in
        '' | [!A-Za-z0-9@._:-]* | *[!A-Za-z0-9@._:-]*) return 1 ;;
    esac
    case "$1" in
        *.service | *.timer | *.socket | *.target | *.path) return 0 ;;
    esac
    return 1
}

# A deploy destination is a host tree, never /etc: the helper writes the target,
# staging and previous slot and nothing else.
valid_deploy_path() {
    local path="$1"
    valid_absolute_path "${path}" || return 1
    case "${path}" in
        / | /etc | /etc/* | /usr | /usr/* | /bin | /bin/* | /sbin | /sbin/* | /lib | /lib/* \
            | /boot | /boot/* | /root | /root/* | /var/lib/vps | /var/lib/vps/* \
            | /srv/vps-ops | /srv/vps-ops/* | /dev | /dev/* | /proc | /proc/* | /sys | /sys/*)
            return 1
            ;;
    esac
    return 0
}

# deploy_config_parse <file> <label> <expected-app> [fixture] [relax-artifact]
#
# Fills DEPLOY_CFG or dies with a message naming <label> and the line. The
# fixture flag relaxes the production /srv staging parent (the applier suite
# renders env values under its throwaway root); relax-artifact additionally
# accepts a sandbox artifact path and is used only by vps-deploy's fixture
# suite. A real apply passes 0/0, so the artifact path is always exactly
# /srv/vps-incoming/<app>.tar.gz.
deploy_config_parse() {
    local file="$1" label="$2" expected_app="$3" fixture="${4:-0}" relax_artifact="${5:-0}"
    local line lineno=0 key value
    local -A seen=()

    [ -f "${file}" ] || die "${label}: deploy config ${file} is missing"
    declare -gA DEPLOY_CFG=()

    while IFS= read -r line || [ -n "${line}" ]; do
        lineno=$((lineno + 1))
        line="${line%$'\r'}"
        case "${line}" in
            '' | '#'*) continue ;;
        esac
        if ! [[ "${line}" =~ ^([a-z][a-z0-9_]*)=(.*)$ ]]; then
            die "${label}: line ${lineno} is not a key=value setting: ${line}"
        fi
        key="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[2]}"
        valid_deploy_key "${key}" ||
            die "${label}: line ${lineno}: unknown deploy key ${key}"
        [ -z "${seen[${key}]:-}" ] ||
            die "${label}: line ${lineno}: ${key} is declared twice"
        seen[${key}]=1
        DEPLOY_CFG[${key}]="${value}"
    done <"${file}"

    local app="${DEPLOY_CFG[app]:-}" kind="${DEPLOY_CFG[kind]:-}"
    local service_user="${DEPLOY_CFG[service_user]:-}"
    local target_dir="${DEPLOY_CFG[target_dir]:-}" staging_dir="${DEPLOY_CFG[staging_dir]:-}"
    local artifact="${DEPLOY_CFG[artifact]:-}" upload_user="${DEPLOY_CFG[upload_user]:-}"
    local units="${DEPLOY_CFG[units]:-}"
    local health_url="${DEPLOY_CFG[health_url]:-}" health_unit="${DEPLOY_CFG[health_unit]:-}"
    local health_host="${DEPLOY_CFG[health_host]:-}" health_retries="${DEPLOY_CFG[health_retries]:-}"
    local preserve="${DEPLOY_CFG[preserve]:-}" publish="${DEPLOY_CFG[publish]:-}"
    local target_owner="${DEPLOY_CFG[target_owner]:-}" target_group="${DEPLOY_CFG[target_group]:-}"
    local target_mode="${DEPLOY_CFG[target_mode]:-}" max_bytes="${DEPLOY_CFG[max_bytes]:-}"
    local max_unpacked_bytes="${DEPLOY_CFG[max_unpacked_bytes]:-}"

    [ -n "${app}" ] || die "${label}: missing app="
    [ "${app}" = "${expected_app}" ] ||
        die "${label}: app=${app} does not match ${expected_app}.conf"
    case "${kind}" in
        static | service | oneshot) ;;
        *) die "${label}: kind must be static|service|oneshot, not '${kind}'" ;;
    esac
    valid_name "${service_user}" ||
        die "${label}: invalid service_user '${service_user}'"
    [ -n "${upload_user}" ] || die "${label}: missing upload_user="
    valid_name "${upload_user}" || die "${label}: invalid upload_user ${upload_user}"
    valid_name "${target_owner}" ||
        die "${label}: invalid target_owner '${target_owner}'"
    valid_name "${target_group}" ||
        die "${label}: invalid target_group '${target_group}'"
    valid_mode "${target_mode}" ||
        die "${label}: target_mode must be the form stat -c %a prints (755, not 0755)"
    case "${max_bytes}" in
        '' | *[!0-9]*) die "${label}: max_bytes must be a positive integer" ;;
    esac
    [ "${max_bytes}" -gt 0 ] || die "${label}: max_bytes must be a positive integer"
    case "${max_unpacked_bytes}" in
        '' | *[!0-9]*) die "${label}: max_unpacked_bytes must be a positive integer" ;;
    esac
    [ "${max_unpacked_bytes}" -gt 0 ] ||
        die "${label}: max_unpacked_bytes must be a positive integer"

    for key in target_dir staging_dir artifact; do
        value="${DEPLOY_CFG[${key}]:-}"
        valid_deploy_path "${value}" ||
            die "${label}: ${key} '${value}' must be an absolute host path outside /etc, /usr and the applier's own state"
    done

    # Staging is root-created and root-owned. A staging base inside a deploy
    # identity's home lets that identity rename it between the helper's check
    # and its use, so the production contract confines it to a direct child of
    # /srv named vps-staging or <target-base>.vps-staging. The fixture suite
    # renders env values under its throwaway root, so only production pins the
    # parent; the basename rule still applies everywhere.
    case "$(basename "${staging_dir}")" in
        vps-staging | "$(basename "${target_dir}")".vps-staging) ;;
        *)
            die "${label}: staging_dir '${staging_dir}' must be a root-owned staging base named vps-staging or <target-base>.vps-staging, never a deploy identity's home"
            ;;
    esac
    if [ "${fixture}" -eq 0 ] && [ "$(dirname "${staging_dir}")" != "/srv" ]; then
        die "${label}: staging_dir '${staging_dir}' must live directly under /srv in production (a root-owned staging tree outside every deploy identity's home)"
    fi

    # A12: the upload path is fixed and app-specific, and the message names the
    # same path the check enforces.
    if [ "${relax_artifact}" -eq 0 ]; then
        [ "${artifact}" = "/srv/vps-incoming/${expected_app}.tar.gz" ] ||
            die "${label}: artifact must be /srv/vps-incoming/${expected_app}.tar.gz, not '${artifact}'"
    else
        case "${artifact}" in
            /srv/vps-incoming/*.tar.gz) ;;
            /*) ;;
            *) die "${label}: artifact must be an absolute .tar.gz path, not '${artifact}'" ;;
        esac
    fi
    case "$(basename "${target_dir}")" in
        *"${expected_app}"*) ;;
        *) die "${label}: target_dir ${target_dir} does not carry the app name ${expected_app}" ;;
    esac

    if [ "${kind}" = "static" ]; then
        [ -z "${units}" ] || die "${label}: a static app declares no units (units=${units})"
    else
        [ -n "${units}" ] || die "${label}: kind ${kind} needs at least one unit to restart"
    fi
    local unit
    local -a unit_list=()
    IFS=',' read -r -a unit_list <<<"${units}"
    for unit in "${unit_list[@]}"; do
        [ -n "${unit}" ] || continue
        valid_unit_name "${unit}" || die "${label}: invalid unit name ${unit}"
    done

    if [ -n "${health_url}" ] && [ -n "${health_unit}" ]; then
        die "${label}: declare health_url or health_unit, not both"
    fi
    if [ -z "${health_url}" ] && [ -z "${health_unit}" ]; then
        die "${label}: missing health_url= or health_unit="
    fi
    [ -n "${health_retries}" ] ||
        die "${label}: missing health_retries= (a health check needs a positive retry count)"
    case "${health_retries}" in
        '' | *[!0-9]*) die "${label}: health_retries must be a positive number" ;;
    esac
    [ "${health_retries}" -gt 0 ] || die "${label}: health_retries must be positive"
    if [ -n "${health_url}" ]; then
        case "${health_url}" in
            http://* | https://*) ;;
            *) die "${label}: health_url must start with http:// or https://" ;;
        esac
        case "${health_url}" in
            *' '* | *$'\n'*) die "${label}: health_url must not contain whitespace" ;;
        esac
    else
        valid_unit_name "${health_unit}" ||
            die "${label}: health_unit '${health_unit}' must be a systemd unit name, never a path or a command"
        [ -z "${health_host}" ] ||
            die "${label}: health_host is only valid with health_url"
    fi
    if [ -n "${health_host}" ]; then
        case "${health_host}" in
            *[!A-Za-z0-9.-]*) die "${label}: health_host '${health_host}' is not a hostname" ;;
        esac
    fi

    local entry rel dst
    for entry in ${preserve}; do
        valid_relative_path "${entry}" ||
            die "${label}: preserve entry '${entry}' must be a clean relative path"
        case "${entry}" in
            . | ./*) die "${label}: preserve entry '${entry}' must name a path below the target" ;;
        esac
    done
    for entry in ${publish}; do
        rel="${entry%%:*}"
        dst="${entry#*:}"
        [ "${rel}" != "${entry}" ] ||
            die "${label}: publish entry '${entry}' must be <relative-source>:<absolute-destination>"
        valid_relative_path "${rel}" ||
            die "${label}: publish source '${rel}' must be a clean relative path"
        valid_deploy_path "${dst}" ||
            die "${label}: publish destination '${dst}' must be an absolute host path outside /etc"
    done
}
