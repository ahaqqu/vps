#!/usr/bin/env bash
# tests/sudoers-container.sh — validate the deploy grant with the box's sudo.
#
# The grant is written for the box (Debian 12, sudo 1.9.13). Newer sudo builds
# removed the deprecated `requiretty` option the grant still sets, so the CI
# runner's own visudo rejects a file the box accepts. Judging the file with the
# wrong platform would either redden CI forever or force a change to a file the
# deploy still compares byte-for-byte; validating in a Debian 12 container asks
# the question the box will ask.
#
# The negative control appends a line that is not a sudoers rule; if visudo
# accepts it, the gate is vacuous and this script fails.

set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

command -v docker >/dev/null 2>&1 ||
    { printf 'sudoers-container: docker is required for this gate\n' >&2; exit 1; }

docker run --rm -v "${REPO}:/m:ro" debian:12 sh -c '
    set -eu
    apt-get update -qq >/dev/null
    apt-get install -y -qq sudo >/dev/null
    visudo -cf /m/kajianq/sudoers/kajianq-deploy
    printf "not_a_rule\n" >/tmp/bad-sudoers
    if visudo -cf /tmp/bad-sudoers >/dev/null 2>&1; then
        echo "sudoers-container: negative control passed — the gate is vacuous" >&2
        exit 1
    fi
    echo "sudoers-container: OK"
'
