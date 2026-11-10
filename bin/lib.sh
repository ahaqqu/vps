#!/usr/bin/env bash
# bin/lib.sh — the applier's library entry point.
#
# Sourced by bin/apply, bin/plan, bin/bootstrap and the tests; never executed on
# its own. The implementation lives in focused modules under bin/lib/ so one
# concern (manifest parsing, rendering, destination planning, checkout guards,
# reading a logrotate config without letting it act on the host) can be reviewed
# and tested without reading the other three. Sourcing order is the dependency
# order: the shared deploy-config grammar first, then the applier-side helpers
# that build on it.
#
# The shared grammar file is also installed as /usr/local/lib/vps-deploy-config.sh
# and sourced by /usr/local/sbin/vps-deploy; putting it in the repository once is
# what keeps the applier's validator and the helper's `load_config` from
# drifting apart.
#
# Every input here is read from a verified commit, never from the working tree:
# manifests are enumerated with `git ls-tree`, their bytes and every source's
# bytes are read with `git cat-file`, and a symlink or gitlink blob is refused
# for either. A file that is not tracked at that commit cannot be parsed or
# installed, however it appears in the checkout.

# shellcheck shell=bash

_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=vps/lib/vps-deploy-config.sh
. "${_LIB_DIR}/../vps/lib/vps-deploy-config.sh"

# shellcheck source=bin/lib/common.sh
. "${_LIB_DIR}/lib/common.sh"
# shellcheck source=bin/lib/manifest.sh
. "${_LIB_DIR}/lib/manifest.sh"
# shellcheck source=bin/lib/render.sh
. "${_LIB_DIR}/lib/render.sh"
# shellcheck source=bin/lib/plan.sh
. "${_LIB_DIR}/lib/plan.sh"
# shellcheck source=bin/lib/protection.sh
. "${_LIB_DIR}/lib/protection.sh"
# shellcheck source=bin/lib/checkout.sh
. "${_LIB_DIR}/lib/checkout.sh"
# shellcheck source=bin/lib/logrotate.sh
. "${_LIB_DIR}/lib/logrotate.sh"
# shellcheck source=bin/lib/nginx.sh
. "${_LIB_DIR}/lib/nginx.sh"
# shellcheck source=bin/lib/systemd.sh
. "${_LIB_DIR}/lib/systemd.sh"
