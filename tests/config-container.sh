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
# The `su` half is asked with the capability set the applier's unit really has
# and in Debian's real directory state: NoNewPrivileges=yes leaves logrotate no
# CAP_SETUID, so the live stanza fails on the euid switch, and the copy the
# applier validates — the directive rewritten to a root-to-root no-op — has to
# parse under the same restriction while the log directory is 1775
# root:postgres. Dropping the directive instead is refused by the parent
# directory check, so both shapes are pinned here.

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
    # postgresql-common leaves this at 1775 root:postgres on the box. logrotate
    # only refuses a file in a group-writable directory whose group is not root
    # when the stanza has no su directive (the flag the directive sets skips the
    # check), so the state has to exist for the live stanza to be judged against
    # it — and the file has to exist for the check to run at all.
    mkdir -p /var/log/postgresql
    chown root:postgres /var/log/postgresql
    chmod 1775 /var/log/postgresql
    printf "postgres log line\n" >/var/log/postgresql/postgresql-16-main.log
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
    # and rewrites it to a root-to-root no-op in the copy the parser reads. All
    # three shapes are pinned here against the real binary.
    su_stanza=
    for conf in /tmp/conf/*; do
        grep -qE "^[[:space:]]*su[[:space:]]" "$conf" && su_stanza="$conf"
    done
    if [ -z "$su_stanza" ]; then
        echo "config-container: no stanza declares su — the capability gate is vacuous" >&2
        exit 1
    fi
    sed "s/^\([[:space:]]*\)su[[:space:]].*$/\1su root root/" "$su_stanza" >/tmp/conf-rootroot
    sed "s/^\([[:space:]]*su[[:space:]].*\)$/#\1/" "$su_stanza" >/tmp/conf-dropped
    chmod 600 /tmp/conf-rootroot /tmp/conf-dropped

    # Dropping the directive must be refused by the real parent-directory check,
    # even as full root: this is what a comment-out fix ships, and the 1775 state
    # above is what makes the check fire.
    if out="$(logrotate --debug /tmp/conf-dropped 2>&1)"; then
        echo "config-container: dropping the su directive parsed — the parent directory check is not exercised: $out" >&2
        exit 1
    fi
    case "$out" in
        *"parent directory has insecure permissions"*) ;;
        *) echo "config-container: dropping su failed for another reason: $out" >&2; exit 1 ;;
    esac

    # The live stanza cannot switch to postgres without CAP_SETUID ...
    if out="$(setpriv --bounding-set=-setuid,-setgid logrotate --debug "$su_stanza" 2>&1)"; then
        echo "config-container: $su_stanza reads without CAP_SETUID — reproduction is stale: $out" >&2
        exit 1
    fi
    case "$out" in
        *"error switching euid"*) ;;
        *) echo "config-container: $su_stanza failed for another reason: $out" >&2; exit 1 ;;
    esac

    # ... and the copy the applier validates parses under that same restriction,
    # in the same directory state.
    if out="$(setpriv --bounding-set=-setuid,-setgid logrotate --debug /tmp/conf-rootroot 2>&1)"; then
        case "$out" in
            *"reading config file /tmp/conf-rootroot"*) ;;
            *) echo "config-container: no parse evidence for the applier copy: $out" >&2; exit 1 ;;
        esac
    else
        echo "config-container: the applier copy failed: $out" >&2
        exit 1
    fi
    case "$out" in
        *Ignoring* | *"error:"*)
            echo "config-container: the applier copy was not read: $out" >&2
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
