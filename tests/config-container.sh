#!/usr/bin/env bash
# tests/config-container.sh — validate the two root-only configs with the box's
# own tools: the deploy grant with the box's sudo, and the logrotate files with
# a root logrotate.
#
# Both need the platform, not the runner: newer sudo removed the deprecated
# `requiretty` option the grant still sets (Debian 12 accepts it), and a
# logrotate file with `su postgres postgres` cannot be read by a non-root CI
# user at all. Judging them on the runner would either redden CI forever or
# force changes to files the deploy still compares byte-for-byte. A Debian 12
# container asks the question the box will ask.
#
# Both gates have a negative control: a file the tool must reject, so a green
# line here cannot be vacuous.
#
# The `su` half is asked with the capability set the applier's unit really has:
# NoNewPrivileges=yes leaves logrotate no CAP_SETUID, so the live stanza fails
# on the euid switch and the copy the applier validates — the same directive
# commented out — has to parse under the same restriction.

set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

command -v docker >/dev/null 2>&1 ||
    { printf 'config-container: docker is required for this gate\n' >&2; exit 1; }

docker run --rm -v "${REPO}:/m:ro" debian:12 sh -c '
    set -eu
    apt-get update -qq >/dev/null
    apt-get install -y -qq sudo logrotate util-linux >/dev/null

    for grant in /m/*/sudoers/*; do
        [ -f "$grant" ] || continue
        visudo -cf "$grant"
    done
    printf "not_a_rule\n" >/tmp/bad-sudoers
    if visudo -cf /tmp/bad-sudoers >/dev/null 2>&1; then
        echo "config-container: sudoers negative control passed — gate is vacuous" >&2
        exit 1
    fi

    # Copy first: logrotate ignores a config file owned by a non-root user,
    # and the checkout is mounted with runner-user ownership. The postgres
    # rotation drops privileges to the postgres account, so the container needs
    # that account for the same reason the box has it.
    useradd -r -U -M -s /usr/sbin/nologin postgres 2>/dev/null || true
    mkdir -p /tmp/conf
    cp /m/kajianq/logrotate/* /m/host/logrotate/* /tmp/conf/
    chown root:root /tmp/conf/*
    for conf in /tmp/conf/*; do
        if ! out="$(logrotate --debug "$conf" 2>&1)"; then
            echo "config-container: logrotate failed on $conf: $out" >&2
            exit 1
        fi
        if printf '%s' "$out" | grep -qE "Ignoring |^error:"; then
            echo "config-container: logrotate did not read $conf: $out" >&2
            exit 1
        fi
        case "$out" in
            *"reading config file $conf"*) ;;
            *) echo "config-container: no parse evidence for $conf: $out" >&2; exit 1 ;;
        esac
    done

    # The applier unit sets NoNewPrivileges=yes, which leaves its logrotate no
    # CAP_SETUID: a debug run over a stanza with `su` dies on the euid switch
    # before it judges anything else. The applier validates the directive itself
    # and reads a copy with it commented out. Both halves are pinned here against
    # the real binary, with the capability set dropped the way the unit drops it,
    # so the fixture stub cannot make this green for the wrong reason.
    su_stanza=
    for conf in /tmp/conf/*; do
        grep -qE "^[[:space:]]*su[[:space:]]" "$conf" && su_stanza="$conf"
    done
    if [ -z "$su_stanza" ]; then
        echo "config-container: no stanza declares su — the capability gate is vacuous" >&2
        exit 1
    fi
    sed "s/^\([[:space:]]*su[[:space:]].*\)$/#\1/" "$su_stanza" >/tmp/conf-neutral
    chmod 600 /tmp/conf-neutral
    if out="$(setpriv --bounding-set=-setuid,-setgid logrotate --debug "$su_stanza" 2>&1)"; then
        echo "config-container: $su_stanza reads without CAP_SETUID — reproduction is stale: $out" >&2
        exit 1
    fi
    case "$out" in
        *"error switching euid"*) ;;
        *) echo "config-container: $su_stanza failed for another reason: $out" >&2; exit 1 ;;
    esac
    if out="$(setpriv --bounding-set=-setuid,-setgid logrotate --debug /tmp/conf-neutral 2>&1)"; then
        case "$out" in
            *"reading config file /tmp/conf-neutral"*) ;;
            *) echo "config-container: no parse evidence for the neutralised copy: $out" >&2; exit 1 ;;
        esac
    else
        echo "config-container: the neutralised copy failed: $out" >&2
        exit 1
    fi
    case "$out" in
        *Ignoring* | *"error:"*)
            echo "config-container: the neutralised copy was not read: $out" >&2
            exit 1
            ;;
    esac

    printf "not_a_directive 1\n" >/tmp/bad-logrotate
    if logrotate --debug /tmp/bad-logrotate >/dev/null 2>&1; then
        echo "config-container: logrotate negative control passed — gate is vacuous" >&2
        exit 1
    fi
    echo "config-container: OK"
'
