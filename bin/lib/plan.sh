#!/usr/bin/env bash
# bin/lib/plan.sh — destination resolution and the one action classifier shared
# by the plan and the installer. Sourced by bin/lib.sh; never executed on its
# own.

# shellcheck shell=bash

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
