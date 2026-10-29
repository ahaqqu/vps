#!/usr/bin/env bash
# tests/postgres.test.sh
#
# Invariant under test: the Postgres drop-in lands in the RUNNING cluster's
# version directory, not the first one the glob matches. Adversarial fixture: a
# box with 16 and 17 installed and 17 online — the old code installed the file
# into 16. Also: an ambiguous glob with no online answer is refused even when
# pg_config names an installed version (pg_lsclusters is authoritative once it
# answers), and a major-version upgrade moves the file (the old version
# directory is removed by the applied-set diff). When pg_lsclusters is absent,
# pg_config's installed major is the fallback and is expected to resolve.

# shellcheck disable=SC2119  # run_apply deliberately takes no arguments
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
BASE="${SANDBOX}"
case_dir() {
    SANDBOX="${BASE}/$1"
    mkdir -p "${SANDBOX}"
    STUB_LOG="${SANDBOX}/stub.log"
    LOG="${SANDBOX}/apply.log"
    export STUB_LOG
    make_stubs
    make_root
    make_env
    make_repo
}

# --- 1. 16 installed, 17 running: only 17 gets the file --------------------
case_dir online-17
mkdir -p "${ROOT}/etc/postgresql/17/main/conf.d"
PG_LSCLUSTERS_OUTPUT="$(printf '%s\n%s' \
    '16 main 5432 down postgres /var/lib/postgresql/16/main /var/log/postgresql/postgresql-16-main.log' \
    '17 main 5433 online postgres /var/lib/postgresql/17/main /var/log/postgresql/postgresql-17-main.log')"
export PG_LSCLUSTERS_OUTPUT
run_apply
assert_status 0 "apply with 16 installed and 17 online"
assert_file_exists "${ROOT}/etc/postgresql/17/main/conf.d/99-kajianq.conf"
assert_no_file "${ROOT}/etc/postgresql/16/main/conf.d/99-kajianq.conf"
assert_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" \
    "${ROOT}/etc/postgresql/17/main/conf.d/99-kajianq.conf" "the applied set records the online cluster"
assert_contains "$(cat "${STUB_LOG}")" "pg_lsclusters -h" "the online cluster was asked for, not guessed"
unset PG_LSCLUSTERS_OUTPUT

# --- 2. a major-version upgrade converges: 16 -> 17 ------------------------
case_dir upgrade
PG_LSCLUSTERS_OUTPUT="16 main 5432 online postgres /var/lib/postgresql/16/main /var/log/postgresql/postgresql-16-main.log"
export PG_LSCLUSTERS_OUTPUT
run_apply
assert_status 0 "baseline on 16"
assert_file_exists "${ROOT}/etc/postgresql/16/main/conf.d/99-kajianq.conf"
mkdir -p "${ROOT}/etc/postgresql/17/main/conf.d"
PG_LSCLUSTERS_OUTPUT="17 main 5433 online postgres /var/lib/postgresql/17/main /var/log/postgresql/postgresql-17-main.log"
run_apply
assert_status 0 "apply after the cluster moved to 17"
assert_file_exists "${ROOT}/etc/postgresql/17/main/conf.d/99-kajianq.conf"
assert_no_file "${ROOT}/etc/postgresql/16/main/conf.d/99-kajianq.conf"
assert_not_contains "$(cat "${ROOT}/var/lib/vps/applied.tsv")" "/etc/postgresql/16/" \
    "the applied set no longer names the old version directory"
unset PG_LSCLUSTERS_OUTPUT

# --- 3. an ambiguous glob with no online answer is refused ----------------
case_dir ambiguous
mkdir -p "${ROOT}/etc/postgresql/17/main/conf.d"
PG_LSCLUSTERS_OUTPUT=""
# A matching installed version must not be used to resolve the ambiguity: the
# stub would make the applier install into 16 if it consulted pg_config.
PG_CONFIG_VERSION_OUTPUT="PostgreSQL 16.4"
export PG_LSCLUSTERS_OUTPUT PG_CONFIG_VERSION_OUTPUT
run_apply
assert_ne "${LAST_STATUS}" "0" "an ambiguous postgres destination is refused"
assert_contains "${LAST_OUTPUT}" "cannot tell which Postgres cluster is running" "names the ambiguity"
assert_contains "$(cat "${STUB_LOG}")" "pg_lsclusters -h" "the online-cluster probe ran"
assert_not_contains "$(cat "${STUB_LOG}")" "pg_config --version"     "pg_config is not consulted once pg_lsclusters has answered"
assert_no_file "${ROOT}/etc/postgresql/16/main/conf.d/99-kajianq.conf"
assert_no_file "${ROOT}/etc/postgresql/17/main/conf.d/99-kajianq.conf"
assert_no_file "${ROOT}/var/lib/vps/applied"
unset PG_LSCLUSTERS_OUTPUT PG_CONFIG_VERSION_OUTPUT

# --- 4. without pg_lsclusters, pg_config resolves the installed major ------
case_dir pg-config-fallback
# Earlier cases prepended their own stub directories to PATH, and a CI runner
# ships a real pg_lsclusters; this case needs the tool genuinely absent. Keep
# the newest stubs and rebuild the rest of PATH as symlinks without any
# pg_lsclusters executable.
rm -f "${STUB_DIR}/pg_lsclusters"
clean_bin="${SANDBOX}/clean-bin"
mkdir -p "${clean_bin}"
IFS=':' read -r -a path_parts <<<"${PATH}"
for part in "${path_parts[@]}"; do
    case "${part}" in
        */vps-test.*/stubs) continue ;;
    esac
    [ -d "${part}" ] || continue
    for exe in "${part}"/*; do
        [ -e "${exe}" ] || continue
        name="${exe##*/}"
        [ "${name}" = "pg_lsclusters" ] && continue
        [ -e "${clean_bin}/${name}" ] || ln -s "${exe}" "${clean_bin}/${name}"
    done
done
PATH="${STUB_DIR}:${clean_bin}"
export PATH
mkdir -p "${ROOT}/etc/postgresql/17/main/conf.d"
PG_CONFIG_VERSION_OUTPUT="PostgreSQL 17.4"
export PG_CONFIG_VERSION_OUTPUT
run_apply
assert_status 0 "the pg_config fallback resolves when pg_lsclusters is absent"
assert_file_exists "${ROOT}/etc/postgresql/17/main/conf.d/99-kajianq.conf"
assert_no_file "${ROOT}/etc/postgresql/16/main/conf.d/99-kajianq.conf"
assert_contains "$(cat "${STUB_LOG}")" "pg_config --version" "pg_config supplied the only available version"
unset PG_CONFIG_VERSION_OUTPUT

finish
