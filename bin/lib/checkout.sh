#!/usr/bin/env bash
# bin/lib/checkout.sh — the git transport and checkout guards.
# Sourced by bin/lib.sh; never executed on its own.

# shellcheck shell=bash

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
# CHECKOUT_COMMIT on success and CHECKOUT_FF=1 when it fast-forwarded — the
# caller must treat every file of the tree it sourced before this call as
# stale (bin/apply re-execs; see the note there).
verify_checkout() {
    local repo="$1" fixture="$2" key="${3:-}" branch dirty local_sha remote_sha
    # shellcheck disable=SC2034  # read by bin/apply through the global
    CHECKOUT_FF=0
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
            # shellcheck disable=SC2034  # read by bin/apply through the global
            CHECKOUT_FF=1
        else
            die "refusing: the checkout has commits that are not on origin/${VPS_PROTECTED_BRANCH} (unpushed or unmerged)"
        fi
    fi
    # shellcheck disable=SC2034  # read by bin/apply and bin/bootstrap
    CHECKOUT_COMMIT="$(git -C "${repo}" rev-parse HEAD)"
}
