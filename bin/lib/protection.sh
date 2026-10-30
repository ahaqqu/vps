#!/usr/bin/env bash
# bin/lib/protection.sh — the recorded branch-protection decision.
# Sourced by bin/lib.sh; never executed on its own.

# shellcheck shell=bash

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
