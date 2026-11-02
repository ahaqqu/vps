#!/usr/bin/env bash
# bin/lib/nginx.sh — the main config the applier wraps around a rendered nginx
# site for validation.
#
# Sourced by bin/lib.sh (so bin/apply and bin/plan share it) and directly by
# tests/nginx-container.sh, which must exercise the production wrapper rather
# than a copy: a wrapper only the gate builds can drift from the one the box
# runs, and the tests then pass while the box breaks. Never executed on its own.

# shellcheck shell=bash

# nginx_validator_conf <prefix> <site-include>
#
# Print the `nginx -t` main config for one rendered site. Two deliberate
# choices, both load-bearing:
#
#   - `user www-data` names the box's worker user (its /etc/nginx/nginx.conf
#     names www-data). `nginx -t` re-owns every configured temp path to the user
#     it would run as, or to the compile-time default when none is named
#     (`nobody` on Debian's package, `nginx` on the official image), so an
#     unnamed wrapper would leave a site's spill directory owned by the wrong
#     account on every validation pass. nginx ignores the directive, with a
#     warning, when the validator is not root.
#   - The five `*_temp_path` directives keep validation's own spill files under
#     <prefix>. `nginx -t` initialises every configured temp path, so a wrapper
#     that named none would create and chown the packaged /var/lib/nginx tree on
#     every pass — host state no transaction records. A site that declares an
#     absolute path still gets that path created and owned by `user`, which is
#     what the manifest's directory rows converge.
nginx_validator_conf() {
    local prefix="$1" site="$2"
    cat <<EOF
worker_processes 1;
user www-data;
pid nginx.pid;
error_log stderr;
events {}
http {
    client_body_temp_path ${prefix}/client-body;
    proxy_temp_path ${prefix}/proxy;
    fastcgi_temp_path ${prefix}/fastcgi;
    uwsgi_temp_path ${prefix}/uwsgi;
    scgi_temp_path ${prefix}/scgi;
    include ${site};
}
EOF
}
