#!/usr/bin/env bash
# tests/verify-units.sh — CI's real check of every shipped systemd file.
#
# Each unit is verified against a private root holding only that file, so the
# verdict is about the repository's unit and not about the runner's other
# packages: a plain `systemd-analyze verify` loads the host dependency graph and
# reports unrelated units' warnings. Parse warnings are promoted to failures for
# the same reason the applier promotes them — some systemd versions print a
# malformed directive and still exit 0.
#
# The defect list must stay in step with validate_systemd() in bin/apply.

set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# One definition of the defect patterns, shared with the applier's validator.
# shellcheck source=bin/lib.sh
. "${REPO}/bin/lib.sh"
failed=0
checked=0

for unit in "${REPO}"/*/systemd/*; do
    [ -f "${unit}" ] || continue
    name="$(basename "${unit}")"
    root="$(mktemp -d "${TMPDIR:-/tmp}/vps-unit.XXXXXX")"
    mkdir -p "${root}/etc/systemd/system"
    # Gunbatte's unit is a template rendered from /etc/gunbatte/proxy.env. The
    # gate verifies the file the applier would install, so substitute the same
    # kinds of values here; anything left is a placeholder the applier would
    # have refused.
    case "${name}" in
        gunbatte.service)
            sed -e 's|__GUNBATTE_USER__|kajianq-deploy|g' \
                -e 's|__GUNBATTE_DIR__|/home/kajianq-deploy/gunbatte|g' \
                -e 's|__GUNBATTE_GAME_HOST__|play.gunbatte.example.org|g' \
                -e 's|__GUNBATTE_PORT__|8321|g' \
                "${unit}" >"${root}/etc/systemd/system/${name}"
            ;;
        *)
            cp -- "${unit}" "${root}/etc/systemd/system/${name}"
            ;;
    esac
    out="$(systemd-analyze verify --root="${root}" "${name}" 2>&1 || true)"
    rm -rf "${root}"
    checked=$((checked + 1))
    if printf '%s' "${out}" | grep -qiE "${SYSTEMD_DEFECT_RE}"; then
        printf 'verify-units: %s: %s\n' "${name}" "${out}" >&2
        failed=1
    fi
done

[ "${checked}" -gt 0 ] || {
    printf 'verify-units: no unit files found\n' >&2
    exit 1
}
[ "${failed}" -eq 0 ] || exit 1
printf 'verify-units: OK (%d files)\n' "${checked}"
