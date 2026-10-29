#!/usr/bin/env bash
# bin/lib.sh — manifest parsing, rendering and plan helpers shared by the host
# applier. Sourced by bin/apply and bin/plan; never executed on its own.
#
# The per-project manifest is the applier's whole input: which files a project
# owns, where they go, how they render and how they are validated. Keeping one
# table per project, parsed by this one function, is what makes "a project's
# change cannot install something somewhere else" checkable rather than a
# convention — and bin/plan shows a reviewer the same table the applier reads.

# shellcheck shell=bash

VPS_PROTECTED_BRANCH="${VPS_PROTECTED_BRANCH:-main}"
# Read by bin/apply and bin/bootstrap.
# shellcheck disable=SC2034
VPS_STATE_DIR_NAME="var/lib/vps"

log() { printf 'vps: %s\n' "$*"; }
warn() { printf 'vps: WARNING: %s\n' "$*" >&2; }
die() {
    printf 'vps: ERROR: %s\n' "$*" >&2
    exit 1
}

# --- manifest model ----------------------------------------------------------
# Parallel indexed arrays, one entry per artifact row, plus per-project
# associative arrays. Bash has no structs; the indexes are the contract between
# parse_manifest and the install/validate loops, so every consumer uses these
# names and never re-splits the raw row.
MANIFEST_PROJECTS=()
ART_COUNT=0
declare -A ENV_FILE=()
# shellcheck disable=SC2034
declare -A ENV_EXAMPLE=()
declare -A REQUIRES=()
declare -A PROJECT_DIR=()
ENABLES=()
ENABLE_NOWS=()
RESET_FAILED_UNITS=()

ART_PROJECT=()
ART_KIND=()
ART_SRC=()
ART_DST=()
ART_OWNER=()
ART_GROUP=()
ART_MODE=()
ART_VALIDATOR=()

# Every `*/manifest` under the checkout, in a stable order.
manifest_files() {
    local repo="$1" dir
    for dir in "${repo}"/*/; do
        if [ -f "${dir}manifest" ]; then
            printf '%s\n' "${dir}manifest"
        fi
    done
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
        *'/../'* | */.. | *'/./'* | *'/.' | *'//'*) return 1 ;;
    esac
    return 0
}

valid_relative_path() {
    case "$1" in
        /* | '' | *$'\n'* | *'|'* | *' '*) return 1 ;;
        *'/../'* | */.. | *'/./'* | *'/.' | *'//'*) return 1 ;;
    esac
    return 0
}

# A mode is what `stat -c %a` prints — the octal value with no leading zero —
# because that is what the unchanged check compares an installed file against.
valid_mode() {
    case "$1" in
        0 | [1-7] | [1-7][0-7] | [1-7][0-7][0-7] | [1-7][0-7][0-7][0-7]) return 0 ;;
        *) return 1 ;;
    esac
}

valid_kind() {
    case "$1" in
        config | render | link | sudoers) return 0 ;;
        *) return 1 ;;
    esac
}

valid_validator() {
    case "$1" in
        nginx | systemd | logrotate | sudoers | shell | none) return 0 ;;
        *) return 1 ;;
    esac
}

# parse_manifests <repo>
#
# Fills the arrays above or exits with a message naming the row. Every rule that
# keeps one project out of another project's files is enforced here, before a
# single byte is rendered:
#   - the directory name, the `project` directive and the project basename of
#     every destination agree (projects other than `host`);
#   - two projects cannot declare the same destination;
#   - a destination is absolute and free of `..`, a source is repository-relative;
#   - a destination that is a glob must carry its literal directory prefix.
parse_manifests() {
    local repo="$1" manifest dir project first_line name
    local line kind src dst owner group mode validator
    local -A seen_project=() seen_dest=()
    local -a f

    for manifest in $(manifest_files "${repo}"); do
        dir="$(dirname "${manifest}")"
        name="$(basename "${dir}")"
        valid_name "${name}" || die "${manifest}: directory name ${name} is not a project name"
        if [ -n "${seen_project[${name}]:-}" ]; then
            die "${manifest}: project ${name} is declared twice"
        fi
        seen_project[${name}]=1
        project=""
        first_line=1
        while IFS= read -r line || [ -n "${line}" ]; do
            line="${line%$'\r'}"
            case "${line}" in
                '' | '#'*) continue ;;
            esac
            IFS='|' read -r -a f <<<"${line}" || true
            if [ "${first_line}" -eq 1 ] && [ "${f[0]:-}" != "project" ]; then
                die "${manifest}: first directive must be project|<name>"
            fi
            first_line=0
            case "${f[0]}" in
                project)
                    [ "${#f[@]}" -eq 2 ] || die "${manifest}: project needs one value"
                    valid_name "${f[1]}" || die "${manifest}: invalid project name ${f[1]}"
                    [ -z "${project}" ] || die "${manifest}: project declared twice"
                    project="${f[1]}"
                    [ "${project}" = "${name}" ] ||
                        die "${manifest}: directory ${name} declares project ${project}"
                    MANIFEST_PROJECTS+=("${project}")
                    PROJECT_DIR[${project}]="${dir}"
                    ;;
                env)
                    [ "${#f[@]}" -eq 2 ] || die "${manifest}: env needs one value"
                    [ -n "${project}" ] || die "${manifest}: env before project"
                    valid_absolute_path "${f[1]}" ||
                        die "${manifest}: env path must be absolute: ${f[1]}"
                    ENV_FILE[${project}]="${f[1]}"
                    ;;
                env_example)
                    [ "${#f[@]}" -eq 2 ] || die "${manifest}: env_example needs one value"
                    [ -n "${project}" ] || die "${manifest}: env_example before project"
                    valid_relative_path "${f[1]}" ||
                        die "${manifest}: env_example must be repository-relative: ${f[1]}"
                    # shellcheck disable=SC2034  # read by bin/plan
                    ENV_EXAMPLE[${project}]="${f[1]}"
                    ;;
                requires)
                    [ "${#f[@]}" -eq 2 ] || die "${manifest}: requires needs one value"
                    [ -n "${project}" ] || die "${manifest}: requires before project"
                    REQUIRES[${project}]="${f[1]}"
                    ;;
                enable | enable_now | reset_failed)
                    [ "${#f[@]}" -eq 2 ] || die "${manifest}: ${f[0]} needs one unit name"
                    case "${f[1]}" in
                        *[!a-zA-Z0-9@._-]*) die "${manifest}: invalid unit name ${f[1]}" ;;
                    esac
                    case "${f[0]}" in
                        enable) ENABLES+=("${f[1]}") ;;
                        enable_now) ENABLE_NOWS+=("${f[1]}") ;;
                        reset_failed) RESET_FAILED_UNITS+=("${f[1]}") ;;
                    esac
                    ;;
                artifact)
                    [ "${#f[@]}" -eq 8 ] ||
                        die "${manifest}: artifact needs kind|source|destination|owner|group|mode|validator"
                    [ -n "${project}" ] || die "${manifest}: artifact before project"
                    kind="${f[1]}" src="${f[2]}" dst="${f[3]}"
                    owner="${f[4]}" group="${f[5]}" mode="${f[6]}" validator="${f[7]}"
                    valid_kind "${kind}" || die "${manifest}: unknown artifact kind ${kind}"
                    valid_validator "${validator}" ||
                        die "${manifest}: unknown validator ${validator}"
                    valid_name "${owner}" || die "${manifest}: invalid owner ${owner}"
                    valid_name "${group}" || die "${manifest}: invalid group ${group}"
                    valid_absolute_path "${dst}" ||
                        die "${manifest}: destination must be absolute and clean: ${dst}"
                    if [ "${project}" != "host" ]; then
                        case "$(basename "${dst}")" in
                            *"${project}"*) ;;
                            *) die "${manifest}: destination ${dst} does not carry project ${project} in its basename; only host/ may write a shared path" ;;
                        esac
                    fi
                    if [ "${kind}" = "link" ]; then
                        valid_absolute_path "${src}" ||
                            die "${manifest}: link target must be absolute: ${src}"
                        [ "${mode}" = "-" ] || die "${manifest}: a link's mode must be '-'"
                        [ "${validator}" = "none" ] ||
                            die "${manifest}: a link cannot have validator ${validator}"
                    else
                        valid_relative_path "${src}" ||
                            die "${manifest}: source must be repository-relative: ${src}"
                        valid_mode "${mode}" ||
                            die "${manifest}: mode ${mode} must be the form stat -c %a prints (440, not 0440)"
                        if [ ! -f "${PROJECT_DIR[${project}]}/${src}" ]; then
                            die "${manifest}: source ${src} does not exist under ${PROJECT_DIR[${project}]}"
                        fi
                    fi
                    if [ -n "${seen_dest[${dst}]:-}" ]; then
                        die "${manifest}: destination ${dst} is already declared by ${seen_dest[${dst}]}"
                    fi
                    seen_dest[${dst}]="${project}"
                    ART_PROJECT+=("${project}")
                    ART_KIND+=("${kind}")
                    ART_SRC+=("${src}")
                    ART_DST+=("${dst}")
                    ART_OWNER+=("${owner}")
                    ART_GROUP+=("${group}")
                    ART_MODE+=("${mode}")
                    ART_VALIDATOR+=("${validator}")
                    ART_COUNT=$((ART_COUNT + 1))
                    ;;
                *)
                    die "${manifest}: unknown directive ${f[0]}"
                    ;;
            esac
        done <"${manifest}"
        [ -n "${project}" ] || die "${manifest}: no project directive"
        if [ ! -f "${PROJECT_DIR[${project}]}/README.md" ]; then
            die "${manifest}: project ${project} has no README.md explaining what it owns"
        fi
    done
    return 0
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

# require_env_values <project>
#
# Every placeholder the renderer substitutes must be present and single-line:
# a newline in a value silently splits a directive, and an empty one installs a
# config that systemd/nginx accepts but that cannot work.
require_env_values() {
    local project="$1" var value
    for var in ${REQUIRES[${project}]:-}; do
        value="${!var-}"
        if [ -z "${value}" ]; then
            die "${project}: ${var} is empty or unset (from ${ENV_FILE[${project}]:-the env file})"
        fi
        case "${value}" in
            *$'\n'* | *$'\r'*) die "${project}: ${var} contains a newline" ;;
            *__[A-Z][A-Z0-9_]*__*) die "${project}: ${var} carries an unrendered placeholder" ;;
        esac
    done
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

# resolve_destination <target-root> <destination>
#
# A destination may carry a glob where the host's layout holds a value the
# repository cannot know (the Postgres major version directory). The glob
# resolves to the first existing directory, then the literal file name — the
# same resolution the box's previous installer used. Returns 1 when nothing
# matches, so the caller can skip the artifact instead of writing a literal `*`.
resolve_destination() {
    local root="$1" dst="$2" dirpart base match first=""
    local -a matches
    case "${dst}" in
        *'*'*)
            dirpart="${dst%/*}"
            base="${dst##*/}"
            # Word splitting is the point: compgen prints one path per line.
            # shellcheck disable=SC2207
            matches=($(compgen -G "${root}${dirpart}"))
            for match in "${matches[@]}"; do
                if [ -d "${match}" ]; then
                    first="${match}"
                    break
                fi
            done
            [ -n "${first}" ] || return 1
            printf '%s/%s\n' "${first}" "${base}"
            ;;
        *)
            printf '%s\n' "${root}${dst}"
            ;;
    esac
}

# file_action <staged> <destination> <mode> <owner> <group> <fixture>
# Prints create|modify|unchanged (or replace-link when the destination is a
# symlink a regular file would have to replace).
file_action() {
    local staged="$1" dst="$2" mode="$3" owner="$4" group="$5" fixture="$6"
    if [ -L "${dst}" ]; then
        printf 'replace-link\n'
        return 0
    fi
    if [ ! -e "${dst}" ]; then
        printf 'create\n'
        return 0
    fi
    if ! cmp -s "${staged}" "${dst}"; then
        printf 'modify\n'
        return 0
    fi
    if [ "$(stat -c '%a' "${dst}")" != "${mode}" ]; then
        printf 'modify\n'
        return 0
    fi
    if [ "${fixture}" -eq 0 ] &&
        [ "$(stat -c '%U:%G' "${dst}")" != "${owner}:${group}" ]; then
        printf 'modify\n'
        return 0
    fi
    printf 'unchanged\n'
}

link_action() {
    local target="$1" dst="$2" current
    if [ -L "${dst}" ]; then
        current="$(readlink "${dst}")"
        if [ "${current}" = "${target}" ]; then
            printf 'unchanged\n'
        else
            printf 'modify\n'
        fi
        return 0
    fi
    if [ -e "${dst}" ]; then
        printf 'replace\n'
        return 0
    fi
    printf 'create\n'
}

# --- checkout guard ----------------------------------------------------------
# The applier runs as root, so it must not trust-on-first-use a host key. The
# transport comes from a root-only key and a pinned known_hosts; a local remote
# (the test fixtures) needs nothing.
configure_git_transport() {
    local fixture="$1" key="${2:-/etc/vps/deploy.key}" known_hosts="${3:-/var/lib/vps/known_hosts}"
    [ -z "${GIT_SSH_COMMAND:-}" ] || return 0
    if [ ! -f "${key}" ]; then
        [ "${fixture}" -eq 1 ] && return 0
        die "deploy key ${key} is missing; the applier refuses to fetch without one (see runbook/BOOTSTRAP.md)"
    fi
    [ -f "${known_hosts}" ] ||
        die "${known_hosts} is missing — the applier pins the forge's host key (see runbook/BOOTSTRAP.md)"
    export GIT_SSH_COMMAND="ssh -i ${key} -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=${known_hosts}"
}

# verify_checkout <repo> <fixture> <ssh-key>
#
# Refuses a checkout that is not the protected branch, is dirty, or carries a
# commit the remote protected branch does not have. A checkout that is merely
# behind is fast-forwarded; one that diverged is refused, never merged. Sets
# CHECKOUT_COMMIT on success.
verify_checkout() {
    local repo="$1" fixture="$2" key="${3:-}" branch dirty local_sha remote_sha
    git -C "${repo}" rev-parse --is-inside-work-tree >/dev/null 2>&1 ||
        die "${repo} is not a git checkout"
    branch="$(git -C "${repo}" symbolic-ref --quiet --short HEAD 2>/dev/null)" ||
        die "refusing: the checkout has a detached HEAD; it must be on ${VPS_PROTECTED_BRANCH}"
    [ "${branch}" = "${VPS_PROTECTED_BRANCH}" ] ||
        die "refusing: the checkout is on '${branch}', not the protected branch '${VPS_PROTECTED_BRANCH}'"
    dirty="$(git -C "${repo}" status --porcelain --untracked-files=normal)"
    if [ -n "${dirty}" ]; then
        printf '%s\n' "${dirty}" >&2
        die "refusing: the checkout has uncommitted or untracked changes; the applier only applies a committed tree"
    fi
    configure_git_transport "${fixture}" "${key}"
    log "fetching origin/${VPS_PROTECTED_BRANCH}"
    git -C "${repo}" fetch --quiet --prune origin "${VPS_PROTECTED_BRANCH}" ||
        die "refusing: cannot fetch origin/${VPS_PROTECTED_BRANCH}; the applier never applies state it could not verify"
    local_sha="$(git -C "${repo}" rev-parse HEAD)"
    remote_sha="$(git -C "${repo}" rev-parse "origin/${VPS_PROTECTED_BRANCH}")"
    if [ "${local_sha}" != "${remote_sha}" ]; then
        if git -C "${repo}" merge-base --is-ancestor "${local_sha}" "${remote_sha}"; then
            log "fast-forwarding ${local_sha:0:12} -> ${remote_sha:0:12}"
            git -C "${repo}" merge --ff-only --quiet "origin/${VPS_PROTECTED_BRANCH}" ||
                die "refusing: fast-forward to origin/${VPS_PROTECTED_BRANCH} failed"
        else
            die "refusing: the checkout has commits that are not on origin/${VPS_PROTECTED_BRANCH} (unpushed or unmerged)"
        fi
    fi
    # shellcheck disable=SC2034  # read by bin/apply and bin/bootstrap
    CHECKOUT_COMMIT="$(git -C "${repo}" rev-parse HEAD)"
}
