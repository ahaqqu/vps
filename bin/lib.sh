#!/usr/bin/env bash
# bin/lib.sh — manifest parsing, rendering and plan helpers shared by the host
# applier. Sourced by bin/apply and bin/plan; never executed on its own.
#
# The per-project manifest is the applier's whole input: which files a project
# owns, where they go, how they render and how they are validated. Keeping one
# table per project, parsed by this one function, is what makes "a project's
# change cannot install something somewhere else" checkable rather than a
# convention — and bin/plan shows a reviewer the same table the applier reads.
#
# Every input here is read from a verified commit, never from the working tree:
# manifests are enumerated with `git ls-tree`, their bytes and every source's
# bytes are read with `git cat-file`, and a symlink or gitlink blob is refused
# for either. A file that is not tracked at that commit cannot be parsed or
# installed, however it appears in the checkout.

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
# validated before its transaction is installed. Anything else is a real typo.
# shellcheck disable=SC2034
SYSTEMD_UNIT_ALLOWLIST="postgresql.service"
# Executables that live on the host but not inside the validator's isolated
# root. A destination the same transaction installs is tolerated separately, and
# so is an executable a project manifest names in `deploy_exec`; a path in none
# of those is a typo and fails validation.
# shellcheck disable=SC2034
SYSTEMD_EXEC_ALLOWLIST="/usr/bin/bun /usr/bin/flock"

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
declare -A ENV_FILE=()
# shellcheck disable=SC2034
declare -A ENV_EXAMPLE=()
declare -A REQUIRES=()
ENABLES=()
ENABLE_PROJECTS=()
ENABLE_NOWS=()
ENABLE_NOW_PROJECTS=()
RESET_FAILED_UNITS=()
# Executables a project's own deploy ships (not this transaction). Declared
# explicitly so systemd-analyze's "not executable" warning is tolerated only for
# a path a reviewer can see, never for any path under a deploy target.
DEPLOY_EXECS=()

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
        config | render | link | sudoers | once | once-render) return 0 ;;
        *) return 1 ;;
    esac
}

valid_validator() {
    case "$1" in
        nginx | systemd | logrotate | sudoers | shell | postgres | journald | deploy | env | none) return 0 ;;
        *) return 1 ;;
    esac
}

# A deploy config is a root-only `key=value` file read by /usr/local/sbin/vps-deploy.
# Keeping its grammar here means the applier refuses a malformed config at
# install time, and the helper refuses the same file at run time.
valid_deploy_key() {
    case "$1" in
        app | kind | service_user | target_dir | staging_dir | artifact | upload_user \
            | units | health_url | health_command | health_host | health_retries \
            | state_dir | preserve | publish | limits | target_owner | target_group \
            | target_mode | max_bytes)
            return 0
            ;;
        *) return 1 ;;
    esac
}

# A deploy destination is a host tree, never /etc: the helper writes the target,
# staging and previous slot and nothing else. This is the applier-side half of
# that rule; vps-deploy checks it again before it writes.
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
                /etc/*/env | /etc/*/*.env) printf 'env\n' ;;
                /usr/local/sbin/*) printf 'shell\n' ;;
                *) printf '\n' ;;
            esac
            ;;
    esac
}

# parse_manifests <repo> <rev>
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
#   - the row's validator is the one its destination requires.
parse_manifests() {
    local repo="$1" rev="$2" manifest dir project first_line name
    local line kind src dst owner group mode validator required
    local -A seen_project=() seen_dest=() tracked=()
    local -a f
    local worktree_manifest rel content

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
                enable | enable_now | reset_failed | deploy_exec)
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
                    # A directory is not a file destination, so the basename
                    # rule does not apply: a project's deploy target is its own
                    # tree even when the app name differs from the directory
                    # name. The full path must still carry the project name;
                    # host/ and ops/ are the only shared namespaces.
                    if [ "${project}" != "host" ] && [ "${project}" != "ops" ]; then
                        case "${f[1]}" in
                            *"${project}"*) ;;
                            *) die "${manifest}: directory ${f[1]} does not carry project ${project}; only host/ and ops/ may declare a shared directory" ;;
                        esac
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

    # An enabled unit with no artifact row would be enabled from somewhere the
    # manifest does not declare. Refuse it rather than let a row deletion leave
    # an enable behind.
    local unit i found
    for unit in "${ENABLES[@]}" "${ENABLE_NOWS[@]}"; do
        found=0
        for i in $(seq 0 $((ART_COUNT - 1))); do
            [ "$(basename "${ART_DST[i]}")" = "${unit}" ] && found=1 && break
        done
        [ "${found}" -eq 1 ] ||
            die "enable directive for ${unit} has no artifact row installing it"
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

# decide_dir_action <path> <mode> <owner> <group> <fixture>
#
# Directories are created or have their metadata converged; they are never
# removed by the applied-set diff. Prints create|modify|unchanged or
# `refuse:<reason>`, the same shape as decide_action.
decide_dir_action() {
    local path="$1" mode="$2" owner="$3" group="$4" fixture="$5"
    if [ -L "${path}" ]; then
        printf 'refuse:%s is a symlink where a directory is declared; remove it by hand\n' "${path}"
        return 0
    fi
    if [ ! -e "${path}" ]; then
        printf 'create\n'
        return 0
    fi
    if [ ! -d "${path}" ]; then
        printf 'refuse:%s exists and is not a directory\n' "${path}"
        return 0
    fi
    if [ "$(stat -c '%a' "${path}")" != "${mode}" ]; then
        printf 'modify\n'
        return 0
    fi
    if [ "${fixture}" -eq 0 ] &&
        [ "$(stat -c '%U:%G' "${path}")" != "${owner}:${group}" ]; then
        printf 'modify\n'
        return 0
    fi
    printf 'unchanged\n'
}

# validate_deploy_config <file> <label> <app>
#
# The deploy config is the app's whole runtime contract with vps-deploy: which
# tree is swapped, where the artifact is read from, which units restart and how
# health is proved. A typo in this file would otherwise be discovered by the
# helper after a deploy has already moved the target, so the same grammar is
# enforced before the config is installed. vps-deploy repeats the safe-path and
# required-key checks at run time; this gate is what keeps a bad config off the
# box at all.
validate_deploy_config() {
    local file="$1" label="$2" app="$3" line lineno=0 key value
    local -A seen=()
    local cfg_app="" kind="" service_user="" target_dir="" staging_dir="" artifact=""
    local upload_user="" units="" health_url="" health_command="" health_host=""
    local health_retries="" state_dir="" preserve="" publish="" limits=""
    local target_owner="" target_group="" target_mode="" max_bytes=""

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
        case "${key}" in
            app) cfg_app="${value}" ;;
            kind) kind="${value}" ;;
            service_user) service_user="${value}" ;;
            target_dir) target_dir="${value}" ;;
            staging_dir) staging_dir="${value}" ;;
            artifact) artifact="${value}" ;;
            upload_user) upload_user="${value}" ;;
            units) units="${value}" ;;
            health_url) health_url="${value}" ;;
            health_command) health_command="${value}" ;;
            health_host) health_host="${value}" ;;
            health_retries) health_retries="${value}" ;;
            state_dir) state_dir="${value}" ;;
            preserve) preserve="${value}" ;;
            publish) publish="${value}" ;;
            limits) limits="${value}" ;;
            target_owner) target_owner="${value}" ;;
            target_group) target_group="${value}" ;;
            target_mode) target_mode="${value}" ;;
            max_bytes) max_bytes="${value}" ;;
        esac
    done <"${file}"

    [ -n "${upload_user}" ] || die "${label}: missing upload_user="
    valid_name "${upload_user}" || die "${label}: invalid upload_user ${upload_user}"
    [ -n "${cfg_app}" ] || die "${label}: missing app="
    [ "${cfg_app}" = "${app}" ] ||
        die "${label}: app=${cfg_app} does not match ${app}.conf"
    case "${kind}" in
        static | service | oneshot) ;;
        *) die "${label}: kind must be static|service|oneshot, not '${kind}'" ;;
    esac
    valid_name "${service_user}" ||
        die "${label}: invalid service_user '${service_user}'"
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
    for key in target_dir staging_dir artifact; do
        value="${!key}"
        valid_deploy_path "${value}" ||
            die "${label}: ${key} '${value}' must be an absolute host path outside /etc, /usr and the applier's own state"
    done
    [ -n "${state_dir}" ] || die "${label}: missing state_dir= (use '-' for a stateless app)"
    case "${state_dir}" in
        -) ;;
        *)
            valid_deploy_path "${state_dir}" ||
                die "${label}: state_dir '${state_dir}' must be '-' or an absolute host path outside /etc"
            ;;
    esac
    case "${artifact}" in
        /srv/vps-incoming/*.tar.gz) ;;
        *) die "${label}: artifact must be /srv/vps-incoming/<app>.tar.gz, not '${artifact}'" ;;
    esac
    [ "$(dirname "${staging_dir}")" = "$(dirname "${target_dir}")" ] ||
        die "${label}: staging_dir and target_dir must share a parent directory so the swap is a same-filesystem rename"
    case "$(basename "${target_dir}")" in
        *"${app}"*) ;;
        *) die "${label}: target_dir ${target_dir} does not carry the app name ${app}" ;;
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
        case "${unit}" in
            *[!a-zA-Z0-9@._-]*) die "${label}: invalid unit name ${unit}" ;;
        esac
    done
    if [ -n "${health_url}" ] && [ -n "${health_command}" ]; then
        die "${label}: declare health_url or health_command, not both"
    fi
    if [ -z "${health_url}" ] && [ -z "${health_command}" ]; then
        die "${label}: missing health_url= or health_command="
    fi
    if [ -n "${health_url}" ]; then
        case "${health_url}" in
            http://* | https://*) ;;
            *) die "${label}: health_url must start with http:// or https://" ;;
        esac
        case "${health_url}" in
            *' '* | *$'\n'*) die "${label}: health_url must not contain whitespace" ;;
        esac
        if [ -n "${health_host}" ]; then
            case "${health_host}" in
                *[!A-Za-z0-9.-]*) die "${label}: health_host '${health_host}' is not a hostname" ;;
            esac
        fi
        if [ -n "${health_retries}" ]; then
            case "${health_retries}" in
                *[!0-9]*) die "${label}: health_retries must be a number" ;;
            esac
        fi
    fi
    if [ -n "${health_command}" ]; then
        case "${health_command}" in
            *$'\n'*) die "${label}: health_command must be one line" ;;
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
        [ "${rel}" != "${entry}" ] || die "${label}: publish entry '${entry}' must be <relative-source>:<absolute-destination>"
        valid_relative_path "${rel}" ||
            die "${label}: publish source '${rel}' must be a clean relative path"
        valid_deploy_path "${dst}" ||
            die "${label}: publish destination '${dst}' must be an absolute host path outside /etc"
    done
    case "${limits}" in
        *$'\n'*) die "${label}: limits must be one line" ;;
    esac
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
            *CHANGE_ME*) die "${project}: ${var} still carries the CHANGE_ME template value; fill it in ${ENV_FILE[${project}]:-the env file}" ;;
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

# --- destination resolution --------------------------------------------------
# postgres_online_clusters <target-root>
#
# Prints the conf.d directories of the online Postgres clusters, one per line.
# `pg_lsclusters` is Debian's own view of which cluster is running and, when it
# is installed, its answer is authoritative: no online cluster is a refusal, not
# a cue to guess from `pg_config`, which names what is installed rather than
# what is running. Only when the Debian tool is absent does the installed major
# version become the best available answer. An ambiguous glob with several
# version directories is exactly the state a major upgrade leaves behind, and
# the first directory is not necessarily the running one.
postgres_online_clusters() {
    local root="$1" line version cluster status
    if command -v pg_lsclusters >/dev/null 2>&1; then
        while IFS= read -r line; do
            [ -n "${line}" ] || continue
            # version cluster port status owner data-dir log-file
            read -r version cluster _ status _ <<<"${line}"
            [ "${status}" = "online" ] || continue
            printf '%s/etc/postgresql/%s/%s/conf.d\n' "${root}" "${version}" "${cluster}"
        done < <(pg_lsclusters -h 2>/dev/null || true)
        # The tool answered and named nothing online: return nothing so the
        # caller refuses the ambiguity instead of resolving an installed version.
        return 0
    fi
    if command -v pg_config >/dev/null 2>&1; then
        version="$(pg_config --version 2>/dev/null || true)"
        version="${version#PostgreSQL }"
        version="${version%%[!0-9]*}"
        [ -n "${version}" ] || return 0
        for dir in "${root}"/etc/postgresql/"${version}"/*/conf.d; do
            [ -d "${dir}" ] && printf '%s\n' "${dir}"
        done
    fi
    return 0
}

# resolve_postgres_destination <target-root> <destination>
#
# A Postgres destination is versioned by the host's installed cluster. Pick the
# online one; refuse when several candidates exist and none (or more than one)
# can be identified as running.
resolve_postgres_destination() {
    local root="$1" dst="$2" dirpart base dir online
    local -a candidates=() glob_matches=() online_matches=()
    dirpart="${dst%/*}"
    base="${dst##*/}"
    # shellcheck disable=SC2207
    glob_matches=($(compgen -G "${root}${dirpart}"))
    for dir in "${glob_matches[@]}"; do
        [ -d "${dir}" ] && candidates+=("${dir}")
    done
    case "${#candidates[@]}" in
        0) return 1 ;;
        1)
            printf '%s/%s\n' "${candidates[0]}" "${base}"
            return 0
            ;;
    esac
    while IFS= read -r online; do
        [ -n "${online}" ] || continue
        for dir in "${candidates[@]}"; do
            [ "${dir}" = "${online}" ] && online_matches+=("${dir}")
        done
    done < <(postgres_online_clusters "${root}")
    if [ "${#online_matches[@]}" -eq 1 ]; then
        printf '%s/%s\n' "${online_matches[0]}" "${base}"
        return 0
    fi
    local joined
    joined="$(printf '%s, ' "${candidates[@]}")"
    printf 'vps: ERROR: refusing: %s matches %s directories (%s); cannot tell which Postgres cluster is running — start one, or name the cluster explicitly\n' \
        "${dst}" "${#candidates[@]}" "${joined%, }" >&2
    return 2
}

# resolve_destination <target-root> <destination>
#
# A destination may carry a glob where the host's layout holds a value the
# repository cannot know (the Postgres major version directory). Returns 1 when
# nothing matches, so the caller can skip the artifact instead of writing a
# literal `*`; refuses an ambiguous glob rather than picking the first match.
resolve_destination() {
    local root="$1" dst="$2"
    case "${dst}" in
        /etc/postgresql/*/main/conf.d/*)
            resolve_postgres_destination "${root}" "${dst}"
            return
            ;;
    esac
    case "${dst}" in
        *'*'*)
            local dirpart base match first="" found=0
            local -a matches
            dirpart="${dst%/*}"
            base="${dst##*/}"
            # shellcheck disable=SC2207
            matches=($(compgen -G "${root}${dirpart}"))
            for match in "${matches[@]}"; do
                [ -d "${match}" ] || continue
                found=$((found + 1))
                [ -n "${first}" ] || first="${match}"
            done
            [ "${found}" -gt 0 ] || return 1
            if [ "${found}" -ne 1 ]; then
                printf 'vps: ERROR: refusing: %s matches %s directories; the applier will not guess which one the host uses\n' \
                    "${dst}" "${found}" >&2
                return 2
            fi
            printf '%s/%s\n' "${first}" "${base}"
            ;;
        *)
            printf '%s\n' "${root}${dst}"
            ;;
    esac
}

# decide_action <kind> <staged-or-target> <destination> <mode> <owner> <group> <fixture>
#
# The one classifier both the install and the plan use, so the plan cannot claim
# a state the applier will not perform. Prints create|modify|unchanged or
# `refuse:<reason>`; the reason is the message the applier dies with.
decide_action() {
    local kind="$1" staged="$2" dst="$3" mode="$4" owner="$5" group="$6" fixture="$7" current
    case "${kind}" in
        link)
            if [ -L "${dst}" ]; then
                current="$(readlink "${dst}")"
                if [ "${current}" = "${staged}" ]; then
                    printf 'unchanged\n'
                else
                    printf 'modify\n'
                fi
            elif [ -e "${dst}" ]; then
                printf 'refuse:%s exists and is not a symlink; a link artifact never replaces a real file\n' "${dst}"
            else
                printf 'create\n'
            fi
            return 0
            ;;
        once | once-render)
            # A `once` artifact is installed only when its destination is
            # absent. Its post-install owner is another writer — certbot edits
            # a live site file, the operator edits an env file — so rewriting
            # it on every pass would silently undo their change. The applier
            # still owns the first install; a mode/ownership drift is fixed
            # without touching the bytes.
            if [ -L "${dst}" ]; then
                printf 'refuse:%s is a symlink where a once-installed regular file is declared; remove it by hand so the change is explicit\n' "${dst}"
                return 0
            fi
            if [ -d "${dst}" ]; then
                printf 'refuse:%s is a directory where a once-installed file is declared\n' "${dst}"
                return 0
            fi
            if [ ! -e "${dst}" ]; then
                printf 'create\n'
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
            return 0
            ;;
    esac
    if [ -L "${dst}" ]; then
        printf 'refuse:%s is a symlink where a regular file is declared; remove it by hand so the change is explicit\n' "${dst}"
        return 0
    fi
    if [ -d "${dst}" ]; then
        printf 'refuse:%s is a directory where a file is declared\n' "${dst}"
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

# --- branch-protection decision ----------------------------------------------
# protection_state — prints enforced, absent or unknown.
#
# `gh api` is the only caller that can prove protection is on; it needs a token.
# Without one the answer is `unknown`, and the caller must refuse to arm the
# timer unless the risk is explicitly accepted. This is deliberately not a plan
# check: it asks the repository, not the account tier the PR described.
protection_state() {
    local out
    if ! command -v gh >/dev/null 2>&1; then
        printf 'unknown\n'
        return 0
    fi
    if [ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]; then
        printf 'unknown\n'
        return 0
    fi
    if out="$(gh api "repos/${VPS_REPO_SLUG}/branches/${VPS_PROTECTED_BRANCH}/protection" 2>&1)"; then
        printf 'enforced\n'
        return 0
    fi
    case "${out}" in
        *404* | *"Not Found"*) printf 'absent\n' ;;
        *) printf 'unknown\n' ;;
    esac
}

# read_protection_state <state-dir> — the recorded decision, or nothing.
read_protection_state() {
    local dir="$1"
    [ -f "${dir}/protection" ] || return 0
    sed -n 's/^state=//p' "${dir}/protection" | head -1
}

# write_protection_state <state-dir> <state> <source>
write_protection_state() {
    local dir="$1" state="$2" source="$3" tmp
    mkdir -p "${dir}"
    tmp="${dir}/protection.tmp"
    printf 'state=%s\nsource=%s\nrecorded_at=%s\n' \
        "${state}" "${source}" "$(date -u +%FT%TZ)" >"${tmp}"
    chmod 0600 "${tmp}"
    mv -f "${tmp}" "${dir}/protection"
}

# explain_unprotected — what `--accept-unprotected` accepts, in one place.
explain_unprotected() {
    cat >&2 <<'EOF'
vps: ACCEPTED RISK: branch protection is not enforced on this repository.
vps:   merge rights to it equal root on this box: the timer installs whatever
vps:   the protected branch says on its next tick. A direct push, a merge with
vps:   red CI, or a forward force-push is applied without review, and
vps:   CODEOWNERS is inert without protection.
vps:   Options: (1) enable GitHub branch protection/rulesets (GitHub Pro, ~$4/month);
vps:   (2) make the repository public, where protection is free;
vps:   (3) keep this accepted risk: one writer, never push to main directly,
vps:   always merge a reviewed pull request.
vps:   Recorded in var/lib/vps/protection; vps-apply --status prints it.
EOF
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

# require_checkout_ownership <repo> <fixture>
#
# The applier executes bin/apply, bin/lib.sh and the wrapper out of this
# checkout as root. A checkout owned by, or writable by, a non-root account is
# therefore a root escalation: that account could replace the code between the
# clean check and the exec. Every path must be root-owned and non-writable by
# group/other, and a symlink anywhere in the tree is refused because its target
# is not covered by that check. Fixture mode (a throwaway test tree) skips it.
require_checkout_ownership() {
    local repo="$1" fixture="$2" path offender=""
    [ "${fixture}" -eq 0 ] || return 0
    for path in "${repo}" "${repo}/.git" "${repo}/bin"; do
        [ -e "${path}" ] || continue
        if [ "$(stat -c '%U' "${path}")" != "root" ] ||
            [ "$((8#$(stat -c '%a' "${path}") & 022))" -ne 0 ]; then
            offender="${path}"
            break
        fi
    done
    if [ -z "${offender}" ]; then
        offender="$(find "${repo}" -xdev \( ! -user root -o -perm /022 -o -type l \) -print -quit 2>/dev/null || true)"
    fi
    [ -z "${offender}" ] || die "refusing: ${offender} is not root-owned and writable only by root; the applier runs this checkout's code as root (see runbook/BOOTSTRAP.md §3). Fix with: sudo chown -R root:root ${repo} && sudo chmod -R go-w ${repo}"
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
    require_checkout_ownership "${repo}" "${fixture}"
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
