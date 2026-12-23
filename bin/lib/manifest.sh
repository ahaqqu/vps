#!/usr/bin/env bash
# bin/lib/manifest.sh — the manifest model and parser.
#
# The per-project manifest is the applier's whole input. Every rule that keeps
# one project out of another project's files is enforced here, before a single
# byte is rendered. Sourced by bin/lib.sh; never executed on its own.

# shellcheck shell=bash

# --- manifest model ----------------------------------------------------------
# Parallel indexed arrays, one entry per artifact row, plus per-project
# associative arrays. Bash has no structs; the indexes are the contract between
# parse_manifest and the install/validate loops, so every consumer uses these
# names and never re-splits the raw row.
MANIFEST_PROJECTS=()
ART_COUNT=0
# Directory rows are kept apart from file artifacts: they are ensured but are
# never removed by the applied-set diff, because a directory is a container a
# later deploy may fill with data (the state directories and deploy targets are
# exactly that).
DIR_COUNT=0
DIR_PROJECT=()
DIR_PATH=()
DIR_OWNER=()
DIR_GROUP=()
DIR_MODE=()
# Every `env|` row, in declaration order. A project may declare more than one;
# ENV_FILE keeps the first path for messages and bin/plan.
ENV_PROJECTS=()
ENV_PATHS=()
declare -A ENV_FILE=()
# A project's `env_example|` rows, space-separated in manifest order; bin/plan
# validates and sources each, so a project with several env files plans with
# every declared example's values (vps #56).
# shellcheck disable=SC2034
declare -A ENV_EXAMPLE=()
# A project's `requires|` values, space-separated in manifest order; every
# declared variable is enforced and redacted (vps #56).
# shellcheck disable=SC2034  # read by bin/lib/render.sh from the same sourced library
declare -A REQUIRES=()
ENABLES=()
ENABLE_PROJECTS=()
ENABLE_NOWS=()
ENABLE_NOW_PROJECTS=()
# An explicit, persistent pause: disable the unit and stop any current activation.
# Unlike removing an enable row, this also stops an active timer/service now.
DISABLE_NOWS=()
RESET_FAILED_UNITS=()
# Executables a project's own deploy ships (not this transaction). Declared
# explicitly so systemd-analyze's "not executable" warning is tolerated only for
# a path a reviewer can see, never for any path under a deploy target.
DEPLOY_EXECS=()

# Legacy retirements. A `retire|` row names one file the applier did not install
# (an artifact of a project's previous installer) and the exact sha256 it must
# still have to be removed. The bytes are the authorization: a file whose hash
# differs is refused, never deleted.
RETIRE_COUNT=0
RETIRE_PROJECT=()
RETIRE_PATH=()
RETIRE_SHA256=()

ART_PROJECT=()
ART_KIND=()
ART_SRC=()
ART_DST=()
ART_OWNER=()
ART_GROUP=()
ART_MODE=()
ART_VALIDATOR=()

# Every top-level `<project>/manifest` tracked at <rev>, in a stable order.
# Reading the tree instead of the checkout is what makes an ignored or
# untracked manifest impossible to install.
manifest_files() {
    local repo="$1" rev="$2" path
    while IFS= read -r -d '' path; do
        case "${path}" in
            */*/manifest) continue ;;
            */manifest) printf '%s\n' "${path}" ;;
        esac
    done < <(git -C "${repo}" ls-tree -r -z --name-only "${rev}" --)
}

# git_blob_mode <repo> <rev> <path> — the git mode of <path> at <rev>, or 1.
# ls-tree prints one entry for a file path; a directory path prints its tree
# entry (mode 040000), which callers refuse along with symlinks and gitlinks.
git_blob_mode() {
    local repo="$1" rev="$2" path="$3" entry
    # Paths are validated without spaces or newlines, so the first line is the
    # one entry for this path (a directory prints its tree entry, mode 040000).
    entry="$(git -C "${repo}" ls-tree "${rev}" -- "${path}" 2>/dev/null | head -1)" || return 1
    [ -n "${entry}" ] || return 1
    printf '%s\n' "${entry%% *}"
}

# materialize_source <repo> <rev> <project> <src> <out>
#
# Writes the bytes of a tracked source at <rev> to <out>. The working tree is
# never read: a symlink (mode 120000), a gitlink (160000) or a missing path is
# refused, so ignored and untracked content cannot reach a root-owned
# destination.
materialize_source() {
    local repo="$1" rev="$2" project="$3" src="$4" out="$5" mode
    mode="$(git_blob_mode "${repo}" "${rev}" "${project}/${src}")" ||
        die "${project}/${src} is not tracked at ${rev}; the applier installs only committed files"
    case "${mode}" in
        100644 | 100755) ;;
        120000) die "${project}/${src} is a symlink at ${rev}; the applier installs only regular files" ;;
        160000) die "${project}/${src} is a gitlink at ${rev}; the applier installs only regular files" ;;
        *) die "${project}/${src} is not a regular file at ${rev} (mode ${mode})" ;;
    esac
    git -C "${repo}" cat-file blob "${rev}:${project}/${src}" >"${out}" ||
        die "cannot read ${project}/${src} at ${rev}"
}
valid_kind() {
    case "$1" in
        config | render | link | sudoers | once | once-render) return 0 ;;
        *) return 1 ;;
    esac
}

valid_validator() {
    case "$1" in
        nginx | systemd | logrotate | sudoers | shell | postgres | journald | deploy | none) return 0 ;;
        *) return 1 ;;
    esac
}

# derive_validator <kind> <destination> — the validator a destination requires.
#
# The validator a row declares is not the row's private choice: a file under
# /etc/sudoers.d must be judged by visudo and a unit under /etc/systemd/system
# by systemd-analyze, or the row could opt out of the gate that exists for it.
# An empty result means no rule binds this destination; the row must still name
# a concrete validator (never `none`).
derive_validator() {
    local kind="$1" dst="$2"
    case "${kind}" in
        link) printf 'none\n' ;;
        sudoers) printf 'sudoers\n' ;;
        *)
            case "${dst}" in
                /etc/nginx/*) printf 'nginx\n' ;;
                /etc/systemd/journald.conf.d/*) printf 'journald\n' ;;
                /etc/systemd/system/*) printf 'systemd\n' ;;
                /etc/logrotate.d/*) printf 'logrotate\n' ;;
                /etc/postgresql/*) printf 'postgres\n' ;;
                /etc/sudoers.d/*) printf 'sudoers\n' ;;
                /etc/vps/deploy/*) printf 'deploy\n' ;;
                /usr/local/sbin/*) printf 'shell\n' ;;
                *) printf '\n' ;;
            esac
            ;;
    esac
}

# --- directory namespaces ----------------------------------------------------
# `dir` is the only row that chmods/chowns an existing path without installing
# bytes, so it is the only class that could reach a host tree no project owns.
# Every project (including `host/` and `ops/`) maps to the exact roots it may
# declare; a path is accepted only when it is one of those roots or below it.
# There is no basename or substring rule to satisfy: `/etc` can never match
# because no root is `/etc`, and `..` is refused by valid_absolute_path first.
# Adding a root here is a reviewed manifest-format change, not something a row
# can grant itself.
# shellcheck disable=SC2034  # read through the indirect ${!var} below
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_DIR_NAMESPACE_kajianq="/srv/kajianq /srv/kajianq.vps-staging /etc/kajianq /var/lib/kajianq"
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_DIR_NAMESPACE_homepage="/srv/homepage"
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_DIR_NAMESPACE_gunbatte="/srv/gunbatte /srv/gunbatte.vps-staging /home/kajianq-deploy/gunbatte"
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_DIR_NAMESPACE_rumaq="/srv/rumaq-scraper /srv/rumaq-scraper.vps-staging /etc/rumaq /var/lib/rumaq-scraper /srv/rumaq-app /srv/rumaq-app.vps-staging /etc/rumaq-app /var/lib/rumaq-ops"
# shellcheck disable=SC2034  # read through the indirect ${!var} below
# DokumenQ (DokumenQ DESIGN.md §7.2): the single self-contained state root,
# the future deploy-contract staging tree, and the root-only env/secrets dir.
VPS_DIR_NAMESPACE_dokumenq="/srv/dokumenq /srv/dokumenq.app /srv/dokumenq.app.vps-staging /etc/dokumenq"
# shellcheck disable=SC2034  # read through the indirect ${!var} below
# AutQ: one map covers BOTH instances (production port 8090, staging 8091).
# The staging project is `autq-staging` — a hyphen cannot appear in a bash
# variable name, so it has no map of its own and declares no dir rows; the
# shared roots below are declared by `autq` (see autq/manifest's header).
VPS_DIR_NAMESPACE_autq="/srv/autq.app /srv/autq.app.vps-staging /srv/autq-staging.app /srv/autq-staging.app.vps-staging /etc/autq /etc/autq-staging /var/lib/autq /var/lib/autq-staging /var/lib/autq-ops"
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_DIR_NAMESPACE_vps="/etc/vps/deploy /srv/vps-incoming /srv/vps-staging"
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_DIR_NAMESPACE_ops="/srv/vps-ops"
# host/ deliberately has no directory namespace: shared directories need an
# owning project (or vps/ for the deploy contract's fixed locations).
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_DIR_NAMESPACE_host=""

# valid_dir_namespace <project> <path>
valid_dir_namespace() {
    local project="$1" path="$2" root
    local var="VPS_DIR_NAMESPACE_${project}"
    local allowed="${!var-}"
    for root in ${allowed}; do
        [ "${path}" = "${root}" ] && return 0
        case "${path}" in
            "${root}"/*) return 0 ;;
        esac
    done
    return 1
}

# --- retire namespaces -------------------------------------------------------
# A `retire|` row deletes a file the applier never installed, so the directory
# namespace above is not enough: the path must name the exact legacy file the
# project is replacing, never a directory root or another project's file. The
# sudoers drop-in set keeps its own rule in parse_manifests; every other
# retirement must name one of these exact paths.
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_RETIRE_NAMESPACE_rumaq="/usr/local/sbin/rumaq-scraper-ingest-url /etc/rumaq-scraper/render.env"
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_RETIRE_NAMESPACE_kajianq=""
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_RETIRE_NAMESPACE_autq=""
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_RETIRE_NAMESPACE_homepage=""
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_RETIRE_NAMESPACE_gunbatte=""
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_RETIRE_NAMESPACE_vps=""
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_RETIRE_NAMESPACE_ops=""
# shellcheck disable=SC2034  # read through the indirect ${!var} below
VPS_RETIRE_NAMESPACE_host=""

# valid_retire_path <project> <path>
valid_retire_path() {
    local project="$1" path="$2" root
    local var="VPS_RETIRE_NAMESPACE_${project}"
    local allowed="${!var-}"
    for root in ${allowed}; do
        [ "${path}" = "${root}" ] && return 0
    done
    return 1
}

# dir_components_are_real <absolute-path-under-target-root>
#
# A directory row converges a path that may already exist. A symlink in any
# component would make chmod/chown (and a later file write) land outside the
# namespace the row declared, so every existing component below the target root
# must be a real directory. The target root itself is resolved physically by
# bin/apply before the check.
dir_components_are_real() {
    local path="$1" prefix="" part
    local -a parts
    IFS='/' read -r -a parts <<<"${path#/}"
    for part in "${parts[@]}"; do
        [ -n "${part}" ] || continue
        prefix="${prefix}/${part}"
        if [ -L "${prefix}" ]; then
            return 1
        fi
        [ -e "${prefix}" ] || return 0
    done
    return 0
}

# parse_manifests <repo> <rev> [apply|base]
#
# Fills the arrays above or exits with a message naming the row. Every rule that
# keeps one project out of another project's files is enforced here, before a
# single byte is rendered:
#   - the directory name, the `project` directive and the project basename of
#     every destination agree (projects other than `host`);
#   - two projects cannot declare the same destination;
#   - a destination is absolute and free of `..`, a source is repository-relative
#     and tracked as a regular file at <rev>;
#   - a destination that is a glob must carry its literal directory prefix;
#   - the row's validator is the one its destination requires, an env file is
#     declared with `env|` (never as an artifact), and a `retire|` row names
#     one exact legacy path (a sudoers drop-in or a project-specific file) with
#     a pinned 64-hex sha256.
#
# The `base` argument is only for bin/plan's read-only historical tree: it
# allows a directory row that a later revision removed from the namespace, so
# the plan can show the removal. Artifact, env and retire rules still apply,
# and `bin/apply` always parses in `apply` mode.
parse_manifests() {
    local repo="$1" rev="$2" parse_mode="${3:-apply}" manifest dir project first_line name
    local line kind src dst owner group mode validator required
    local -A seen_project=() seen_dest=() tracked=()
    local -a f
    local worktree_manifest rel content

    case "${parse_mode}" in
        apply | base) ;;
        *) die "parse_manifests: unknown mode ${parse_mode} (expected apply or base)" ;;
    esac

    for worktree_manifest in "${repo}"/*/manifest; do
        [ -e "${worktree_manifest}" ] || continue
        tracked["${worktree_manifest#"${repo}"/}"]=0
    done
    for manifest in $(manifest_files "${repo}" "${rev}"); do
        tracked["${manifest}"]=1
    done
    for worktree_manifest in "${repo}"/*/manifest; do
        [ -e "${worktree_manifest}" ] || continue
        rel="${worktree_manifest#"${repo}"/}"
        [ "${tracked[${rel}]}" -eq 1 ] ||
            die "refusing: ${rel} exists in the checkout but is not tracked at ${rev}; the applier installs only committed manifests (git add it, or remove the file)"
    done

    for manifest in $(manifest_files "${repo}" "${rev}"); do
        # The rows that decide what root installs come from the commit too. A
        # symlink here is followed by an ordinary read, so it could point at a
        # file outside the checkout that root never reviewed.
        case "$(git_blob_mode "${repo}" "${rev}" "${manifest}")" in
            100644 | 100755) ;;
            120000) die "${manifest} is a symlink at ${rev}; the applier reads only a committed regular manifest" ;;
            160000) die "${manifest} is a gitlink at ${rev}; the applier reads only a committed regular manifest" ;;
            "" | *) die "${manifest} is not a tracked regular file at ${rev}" ;;
        esac
        content="$(git -C "${repo}" cat-file blob "${rev}:${manifest}")" ||
            die "${manifest}: cannot read the committed manifest at ${rev}"
        dir="${manifest%/*}"
        name="${dir}"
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
                    ;;
                env)
                    [ "${#f[@]}" -eq 2 ] || die "${manifest}: env needs one value"
                    [ -n "${project}" ] || die "${manifest}: env before project"
                    valid_absolute_path "${f[1]}" ||
                        die "${manifest}: env path must be absolute: ${f[1]}"
                    ENV_PROJECTS+=("${project}")
                    ENV_PATHS+=("${f[1]}")
                    [ -n "${ENV_FILE[${project}]:-}" ] || ENV_FILE[${project}]="${f[1]}"
                    ;;
                env_example)
                    [ "${#f[@]}" -eq 2 ] || die "${manifest}: env_example needs one value"
                    [ -n "${project}" ] || die "${manifest}: env_example before project"
                    valid_relative_path "${f[1]}" ||
                        die "${manifest}: env_example must be repository-relative: ${f[1]}"
                    # Accumulate in manifest order; bin/plan sources every
                    # example, so a multi-env project plans with all of them.
                    # shellcheck disable=SC2034  # read by bin/plan
                    ENV_EXAMPLE[${project}]+="${f[1]} "
                    ;;
                requires)
                    [ "${#f[@]}" -eq 2 ] || die "${manifest}: requires needs one value"
                    [ -n "${project}" ] || die "${manifest}: requires before project"
                    # Accumulate in manifest order: a project may require values
                    # across sections (rumaq's ingest URL and the v2 database
                    # URLs), and every row's variables are enforced (vps #56).
                    # shellcheck disable=SC2034  # read by bin/lib/render.sh
                    REQUIRES[${project}]+="${f[1]} "
                    ;;
                enable | enable_now | disable_now | reset_failed | deploy_exec)
                    [ "${#f[@]}" -eq 2 ] || die "${manifest}: ${f[0]} needs one value"
                    if [ "${f[0]}" = "deploy_exec" ]; then
                        valid_absolute_path "${f[1]}" ||
                            die "${manifest}: deploy_exec must be an absolute path: ${f[1]}"
                        case "${f[1]}" in
                            /etc/*) die "${manifest}: deploy_exec must not name a file under /etc" ;;
                        esac
                        DEPLOY_EXECS+=("${f[1]}")
                        continue
                    fi
                    case "${f[1]}" in
                        *[!a-zA-Z0-9@._-]*) die "${manifest}: invalid unit name ${f[1]}" ;;
                    esac
                    case "${f[0]}" in
                        enable)
                            ENABLES+=("${f[1]}")
                            ENABLE_PROJECTS+=("${project}")
                            ;;
                        enable_now)
                            ENABLE_NOWS+=("${f[1]}")
                            ENABLE_NOW_PROJECTS+=("${project}")
                            ;;
                        disable_now) DISABLE_NOWS+=("${f[1]}") ;;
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
                    # An env file is operator-owned bytes (the `env|` rows): the
                    # applier sources it as root and never installs it, so an
                    # artifact row must not be able to overwrite one.
                    case "${dst}" in
                        /etc/*/env | /etc/*/*.env)
                            die "${manifest}: ${dst} is an operator-owned env file; declare it with env|, not as an artifact"
                            ;;
                    esac
                    # `ops/` is the applier's shared operational surface (the
                    # doctor sweep and the deploy helper's own config). Like
                    # `host/`, it is owned by the box owner and may write a
                    # path whose basename is not its directory name.
                    if [ "${project}" != "host" ] && [ "${project}" != "ops" ]; then
                        case "$(basename "${dst}")" in
                            *"${project}"*) ;;
                            *) die "${manifest}: destination ${dst} does not carry project ${project} in its basename; only host/ and ops/ may write a shared path" ;;
                        esac
                    fi
                    required="$(derive_validator "${kind}" "${dst}")"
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
                        if [ "${validator}" = "none" ]; then
                            die "${manifest}: ${dst} declares validator none; every installed file must name the check that gates it"
                        fi
                        if [ -n "${required}" ] && [ "${validator}" != "${required}" ]; then
                            die "${manifest}: ${dst} must use validator ${required}, not ${validator}"
                        fi
                        case "$(git_blob_mode "${repo}" "${rev}" "${dir}/${src}")" in
                            100644 | 100755) ;;
                            120000) die "${manifest}: source ${src} is a symlink at ${rev}; the applier installs only regular files" ;;
                            160000) die "${manifest}: source ${src} is a gitlink at ${rev}; the applier installs only regular files" ;;
                            "" | *)
                                die "${manifest}: source ${src} is not a tracked regular file at ${rev}"
                                ;;
                        esac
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
                dir)
                    [ "${#f[@]}" -eq 5 ] ||
                        die "${manifest}: dir needs path|owner|group|mode"
                    [ -n "${project}" ] || die "${manifest}: dir before project"
                    valid_absolute_path "${f[1]}" ||
                        die "${manifest}: directory must be absolute and clean: ${f[1]}"
                    valid_name "${f[2]}" || die "${manifest}: invalid directory owner ${f[2]}"
                    valid_name "${f[3]}" || die "${manifest}: invalid directory group ${f[3]}"
                    valid_mode "${f[4]}" ||
                        die "${manifest}: directory mode ${f[4]} must be the form stat -c %a prints (750, not 0750)"
                    # A directory row is confined to the project's explicit
                    # namespace. host/ and ops/ are not exempt; they have their
                    # own (small) maps above. bin/plan may render a historical
                    # base under this same parser to show a removal, and that
                    # tree predates any namespace tightening; only there is the
                    # check relaxed. Every apply parses in `apply` mode.
                    if [ "${parse_mode}" = "apply" ]; then
                        valid_dir_namespace "${project}" "${f[1]}" ||
                            die "${manifest}: directory ${f[1]} is outside ${project}'s directory namespace (a project may only declare its own app-scoped trees)"
                    fi
                    if [ -n "${seen_dest[${f[1]}]:-}" ]; then
                        die "${manifest}: destination ${f[1]} is already declared by ${seen_dest[${f[1]}]}"
                    fi
                    seen_dest[${f[1]}]="${project}"
                    DIR_PROJECT+=("${project}")
                    DIR_PATH+=("${f[1]}")
                    DIR_OWNER+=("${f[2]}")
                    DIR_GROUP+=("${f[3]}")
                    DIR_MODE+=("${f[4]}")
                    DIR_COUNT=$((DIR_COUNT + 1))
                    ;;
                retire)
                    [ "${#f[@]}" -eq 3 ] || die "${manifest}: retire needs path|sha256"
                    [ -n "${project}" ] || die "${manifest}: retire before project"
                    valid_absolute_path "${f[1]}" ||
                        die "${manifest}: retire path must be absolute and clean: ${f[1]}"
                    # A retirement is allowed only for the two legacy classes:
                    # one file directly in the sudoers drop-in set (where the
                    # grants live), or one exact path in the project's retire
                    # namespace. A directory root or a wildcard would let a
                    # manifest delete a host file it does not own. This check is
                    # never relaxed for a base render: history cannot authorize
                    # a deletion the current revision would refuse.
                    case "${f[1]}" in
                        /etc/sudoers.d/?*)
                            case "${f[1]#/etc/sudoers.d/}" in
                                */*) die "${manifest}: retire path must name one file directly under /etc/sudoers.d: ${f[1]}" ;;
                            esac
                            # One project may not retire another project's
                            # grant. The basename rule is the same one artifact
                            # destinations use; host/ and ops/ are the
                            # shared-surface exemption.
                            if [ "${project}" != "host" ] && [ "${project}" != "ops" ]; then
                                case "$(basename "${f[1]}")" in
                                    *"${project}"*) ;;
                                    *) die "${manifest}: retire path ${f[1]} does not carry project ${project} in its basename" ;;
                                esac
                            fi
                            ;;
                        *)
                            valid_retire_path "${project}" "${f[1]}" ||
                                die "${manifest}: retire path ${f[1]} is not a legacy path declared for ${project}"
                            ;;
                    esac
                    [[ "${f[2]}" =~ ^[0-9a-f]{64}$ ]] ||
                        die "${manifest}: retire sha256 must be 64 lowercase hex characters: ${f[2]}"
                    if [ -n "${seen_dest[${f[1]}]:-}" ]; then
                        die "${manifest}: destination ${f[1]} is already declared by ${seen_dest[${f[1]}]}"
                    fi
                    seen_dest[${f[1]}]="${project}"
                    RETIRE_PROJECT+=("${project}")
                    RETIRE_PATH+=("${f[1]}")
                    RETIRE_SHA256+=("${f[2]}")
                    RETIRE_COUNT=$((RETIRE_COUNT + 1))
                    ;;
                *)
                    die "${manifest}: unknown directive ${f[0]}"
                    ;;
            esac
        done <<<"${content}"
        [ -n "${project}" ] || die "${manifest}: no project directive"
        case "$(git_blob_mode "${repo}" "${rev}" "${dir}/README.md")" in
            100644 | 100755) ;;
            *) die "${manifest}: project ${project} has no README.md tracked at ${rev} explaining what it owns" ;;
        esac
    done

    # A service-action unit with no artifact row would be controlled from
    # somewhere the manifest does not declare. Refuse it rather than let a row
    # deletion leave an action behind.
    local unit enabled i found
    for unit in "${ENABLES[@]}" "${ENABLE_NOWS[@]}" "${DISABLE_NOWS[@]}"; do
        found=0
        for i in $(seq 0 $((ART_COUNT - 1))); do
            [ "$(basename "${ART_DST[i]}")" = "${unit}" ] && found=1 && break
        done
        [ "${found}" -eq 1 ] ||
            die "service directive for ${unit} has no artifact row installing it"
    done
    for unit in "${DISABLE_NOWS[@]}"; do
        for enabled in "${ENABLES[@]}" "${ENABLE_NOWS[@]}"; do
            [ "${unit}" != "${enabled}" ] ||
                die "${unit} cannot be both enabled and disable_now in the same manifest set"
        done
    done
    return 0
}
