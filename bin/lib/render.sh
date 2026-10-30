#!/usr/bin/env bash
# bin/lib/render.sh — placeholder rendering, env validation and the deploy
# contract wrapper. Sourced by bin/lib.sh; never executed on its own.

# shellcheck shell=bash

# project_env_paths <project> — the env files this project declares, so a
# refusal names the file(s) the value must come from.
project_env_paths() {
    local project="$1" i paths=""
    for i in "${!ENV_PROJECTS[@]}"; do
        [ "${ENV_PROJECTS[i]}" = "${project}" ] || continue
        paths="${paths:+${paths}, }${ENV_PATHS[i]}"
    done
    printf '%s\n' "${paths:-${ENV_FILE[${project}]:-the env file}}"
}

# require_env_values <project> [template]
#
# Every placeholder the renderer substitutes must be present and single-line:
# a newline in a value silently splits a directive, and an empty one installs a
# config that systemd/nginx accepts but that cannot work. A live apply also
# refuses the template's deliberate CHANGE_ME; bin/plan renders the committed
# example, where that placeholder is expected, so it passes `template`.
require_env_values() {
    local project="$1" mode="${2:-live}" var value where
    where="$(project_env_paths "${project}")"
    for var in ${REQUIRES[${project}]:-}; do
        value="${!var-}"
        if [ -z "${value}" ]; then
            die "${project}: ${var} is empty or unset (from ${where})"
        fi
        case "${value}" in
            *$'\n'* | *$'\r'*) die "${project}: ${var} contains a newline" ;;
            *CHANGE_ME*)
                [ "${mode}" = "template" ] ||
                    die "${project}: ${var} still carries the CHANGE_ME template value; fill it in ${where}"
                ;;
            *__[A-Z][A-Z0-9_]*__*) die "${project}: ${var} carries an unrendered placeholder" ;;
        esac
    done
}

# validate_envfile <file> <label>
#
# The env templates in the repository are not installed (the real files are
# root-only on the box), but they are the contract bin/plan renders with and the
# owner copies at bootstrap. A template that is not a `KEY=value` file, or that
# still carries a `__PLACEHOLDER__`, would either source as something else or
# install an unrendered value; both are refused here before bin/plan uses it.
validate_envfile() {
    local file="$1" label="${2:-$1}" line lineno=0 key
    [ -f "${file}" ] || die "${label}: env file ${file} is missing"
    while IFS= read -r line || [ -n "${line}" ]; do
        lineno=$((lineno + 1))
        line="${line%$'\r'}"
        case "${line}" in
            '' | '#'*) continue ;;
        esac
        if ! [[ "${line}" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            die "${label}: line ${lineno} is not a KEY=value setting: ${line}"
        fi
        key="${BASH_REMATCH[1]}"
        case "${BASH_REMATCH[2]}" in
            *__[A-Z][A-Z0-9_]*__*) die "${label}: line ${lineno} (${key}) carries an unrendered __PLACEHOLDER__" ;;
        esac
    done <"${file}"
}

# render_file <source> <destination> <project>
#
# Pure-bash substitution: sed's replacement syntax would interpret `&`, `\` and
# the delimiter in a value, and a TLS path may contain any of them. The bytes
# outside the placeholders are preserved exactly (the trailing newline included).
render_file() {
    local src="$1" dst="$2" project="$3" text var leftover
    text="$(cat "${src}"; printf x)" || die "cannot read ${src}"
    text="${text%x}"
    for var in ${REQUIRES[${project}]:-}; do
        text="${text//__${var}__/${!var-}}"
    done
    printf '%s' "${text}" >"${dst}" || die "cannot write ${dst}"
    if leftover="$(grep -oE '__[A-Z][A-Z0-9_]*__' "${dst}" | sort -u)"; then
        [ -z "${leftover}" ] ||
            die "$(printf '%s' "${leftover}" | tr '\n' ' ') left unrendered in ${src} — add it to the project's render env and requires line"
    fi
}

# validate_deploy_config <file> <label> <app> [fixture]
#
# The applier half of the shared grammar: the same parser vps-deploy runs at
# deploy time decides whether a contract is installed, so a contract the
# applier accepts cannot be one the helper refuses. The fixture flag is for the
# test suite's throwaway root only; a real apply passes 0.
validate_deploy_config() {
    deploy_config_parse "$1" "$2" "$3" "${4:-0}" 0
}
