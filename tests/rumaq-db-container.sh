#!/usr/bin/env bash
# tests/rumaq-db-container.sh — apply RumaQ's one-time database bootstrap to a
# throwaway PostgreSQL 17 + pgvector cluster and assert the privilege shape.
#
# The bootstrap (rumaq/postgres/bootstrap.sql) is runbook input, never an
# artifact: the applier has no SQL verb, so no other gate would notice a file
# that errors, sets a password or is not idempotent. This gate asks the
# question the box will ask, on the image RumaQ's own CI pins
# (pgvector/pgvector:0.8.0-pg17-trixie: the host's pgvector minor and Debian
# line). It runs the file exactly as the runbook does (psql -X
# -v ON_ERROR_STOP=1 -f, as the postgres superuser), then:
#   - applies it a second time: the catalogue rows it produced must be
#     byte-identical;
#   - asserts the privilege shape twice — with catalogue predicates and by
#     acting as each role (SET SESSION AUTHORIZATION from the superuser session): the migrator
#     creates a table, rumaq_app cannot (in app, private or public) and can
#     neither become the migrator nor switch row security off, rumaq_readonly
#     cannot read private;
#   - proves the assertions are not vacuous: a privilege granted by hand must
#     fail them, a second run of the file must remove it, and a broken file
#     must fail the run.
#
# The cluster lives inside the container only: a private socket directory, no
# TCP listener, no published port, and it is destroyed with the container.

set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

command -v docker >/dev/null 2>&1 ||
    { printf 'rumaq-db-container: docker is required for this gate\n' >&2; exit 1; }

docker run --rm -i --user postgres -v "${REPO}:/m:ro" \
    pgvector/pgvector:0.8.0-pg17-trixie bash -s <<'CONTAINER'
set -Eeuo pipefail
export PGDATA=/tmp/pgdata
BOOTSTRAP=/m/rumaq/postgres/bootstrap.sql

fail() { printf 'rumaq-db-container: %s\n' "$1" >&2; exit 1; }

[ -f "$BOOTSTRAP" ] || fail "$BOOTSTRAP is missing"

initdb -D "$PGDATA" -U postgres -A trust --no-locale --encoding=UTF8 >/dev/null
pg_ctl -D "$PGDATA" -l /tmp/server.log -o "-k /tmp -c listen_addresses=" -w start >/dev/null
trap 'pg_ctl -D "$PGDATA" -w stop >/dev/null 2>&1 || true' EXIT

# q [psql args] — the runbook's psql: no psqlrc, quiet, stop at the first
# error; an error prints as `ERROR:  <SQLSTATE>` and run() keeps the code.
q() { command psql -X -q -h /tmp -U postgres -v ON_ERROR_STOP=1 -v VERBOSITY=sqlstate "$@"; }

# run <sql> — the output of one statement block in rumaq, or its SQLSTATE
run() {
    local out
    out="$(q -d rumaq -At -c "$1" 2>&1)" || { printf '%s\n' "$out" | tail -n 1 | sed 's/^ERROR: *//'; return 0; }
    printf '%s\n' "$out"
}

# expect <wanted-output> <label> <sql>
expect() {
    local want="$1" label="$2" got
    got="$(run "$3")"
    [ "$got" = "$want" ] || fail "$label: wanted [$want], got [$got]"
}

# shape — every privilege the contract promises, as the server answers it.
shape() {
    # Start clean: a shape() call that failed earlier leaves its probe tables.
    q -d rumaq -c "SET client_min_messages = warning; DROP TABLE IF EXISTS app.bootstrap_probe, private.bootstrap_probe, app.bootstrap_probe_app, private.bootstrap_probe_app, public.bootstrap_probe_app" >/dev/null

    # One table per schema, created and owned by the migrator; row security is
    # on, and both reading roles may SELECT the app table (the grant the
    # migrations issue), so what is refused below is refused by schema,
    # ownership or row security — never by a missing table grant.
    expect '' 'the migrator creates tables in app and private' \
        "SET SESSION AUTHORIZATION rumaq_migrator; CREATE TABLE app.bootstrap_probe(id integer PRIMARY KEY, secret text NOT NULL); ALTER TABLE app.bootstrap_probe ENABLE ROW LEVEL SECURITY; INSERT INTO app.bootstrap_probe VALUES (1, 'x'); CREATE TABLE private.bootstrap_probe(id integer); GRANT SELECT ON app.bootstrap_probe TO rumaq_app, rumaq_readonly"

    # --- catalogue ---
    expect 'rumaq_migrator|f|f|f|t' 'rumaq_migrator is LOGIN, not superuser, no CREATEROLE, cannot bypass RLS' \
        "SELECT rolname, rolsuper, rolcreaterole, rolbypassrls, rolcanlogin FROM pg_roles WHERE rolname = 'rumaq_migrator'"
    expect 'rumaq_app|f|f|f|t' 'rumaq_app is LOGIN, not superuser, no CREATEROLE, cannot bypass RLS' \
        "SELECT rolname, rolsuper, rolcreaterole, rolbypassrls, rolcanlogin FROM pg_roles WHERE rolname = 'rumaq_app'"
    expect 'rumaq_readonly|f|f|f|t' 'rumaq_readonly is LOGIN, not superuser, no CREATEROLE, cannot bypass RLS' \
        "SELECT rolname, rolsuper, rolcreaterole, rolbypassrls, rolcanlogin FROM pg_roles WHERE rolname = 'rumaq_readonly'"
    expect '3' 'exactly three rumaq_* roles exist' \
        "SELECT count(*) FROM pg_roles WHERE rolname LIKE 'rumaq\_%'"
    expect '0' 'the file sets no password' \
        "SELECT count(*) FROM pg_authid WHERE rolname LIKE 'rumaq\_%' AND rolpassword IS NOT NULL"
    expect '0' 'rumaq_app and rumaq_readonly own no table' \
        "SELECT count(*) FROM pg_tables WHERE tableowner IN ('rumaq_app', 'rumaq_readonly')"
    expect 'rumaq|postgres|UTF8' 'the database is owned by the superuser and is UTF8' \
        "SELECT datname, pg_get_userbyid(datdba), pg_encoding_to_char(encoding) FROM pg_database WHERE datname = 'rumaq'"
    expect 'app|rumaq_migrator' 'the app schema is owned by the migrator' \
        "SELECT nspname, pg_get_userbyid(nspowner) FROM pg_namespace WHERE nspname = 'app'"
    expect 'private|rumaq_migrator' 'the private schema is owned by the migrator' \
        "SELECT nspname, pg_get_userbyid(nspowner) FROM pg_namespace WHERE nspname = 'private'"
    expect 'pg_trgm|1.6|app' 'pg_trgm 1.6 is installed in app' \
        "SELECT e.extname, e.extversion, n.nspname FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace WHERE e.extname = 'pg_trgm'"
    expect 'vector|0.8.0|app' 'vector 0.8.0 is installed in app (the host pgvector minor)' \
        "SELECT e.extname, e.extversion, n.nspname FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace WHERE e.extname = 'vector'"

    # --- privileges: catalogue predicates ---
    expect 't' 'PUBLIC cannot connect to rumaq' \
        "SELECT NOT has_database_privilege('public', 'rumaq', 'CONNECT')"
    expect 't' 'the three roles can connect' \
        "SELECT bool_and(has_database_privilege(r, 'rumaq', 'CONNECT')) FROM unnest(ARRAY['rumaq_migrator', 'rumaq_app', 'rumaq_readonly']) r"
    expect 'f' 'no role has CREATE on the database itself' \
        "SELECT bool_or(has_database_privilege(r, 'rumaq', 'CREATE')) FROM unnest(ARRAY['rumaq_migrator', 'rumaq_app', 'rumaq_readonly']) r"
    expect 't' 'rumaq_app may use app and private' \
        "SELECT has_schema_privilege('rumaq_app', 'app', 'USAGE') AND has_schema_privilege('rumaq_app', 'private', 'USAGE')"
    expect 't' 'rumaq_app has no CREATE in app, private or public' \
        "SELECT NOT has_schema_privilege('rumaq_app', 'app', 'CREATE') AND NOT has_schema_privilege('rumaq_app', 'private', 'CREATE') AND NOT has_schema_privilege('rumaq_app', 'public', 'CREATE')"
    expect 't' 'rumaq_readonly may use app and has nothing on private' \
        "SELECT has_schema_privilege('rumaq_readonly', 'app', 'USAGE') AND NOT has_schema_privilege('rumaq_readonly', 'private', 'USAGE') AND NOT has_schema_privilege('rumaq_readonly', 'private', 'CREATE')"
    expect 't' 'rumaq_readonly has no CREATE in app' \
        "SELECT NOT has_schema_privilege('rumaq_readonly', 'app', 'CREATE')"

    # --- privileges: acting as each role ---
    # SET SESSION AUTHORIZATION, not SET ROLE: a role taken with SET ROLE is
    # still checked against the superuser session it came from, so a second
    # SET ROLE would succeed. A session authorized as rumaq_app answers exactly
    # as a login of that role would.
    expect '42501' 'rumaq_app cannot create a table in app' \
        "SET SESSION AUTHORIZATION rumaq_app; CREATE TABLE app.bootstrap_probe_app(id integer)"
    expect '42501' 'rumaq_app cannot create a table in private' \
        "SET SESSION AUTHORIZATION rumaq_app; CREATE TABLE private.bootstrap_probe_app(id integer)"
    expect '42501' 'rumaq_app cannot create a table in public' \
        "SET SESSION AUTHORIZATION rumaq_app; CREATE TABLE public.bootstrap_probe_app(id integer)"
    expect 't' 'rumaq_app can use vector under search_path = app, private' \
        "SET SESSION AUTHORIZATION rumaq_app; SET search_path = app, private; SELECT ('[1,2,3]'::vector(3) <=> '[3,2,1]'::vector(3)) >= 0"
    expect 't' 'rumaq_app can use pg_trgm under search_path = app, private' \
        "SET SESSION AUTHORIZATION rumaq_app; SET search_path = app, private; SELECT similarity('word', 'words') > 0"
    expect '0' 'rumaq_app is subject to row security: the row is invisible' \
        "SET SESSION AUTHORIZATION rumaq_app; SELECT count(*) FROM app.bootstrap_probe"
    expect '42501' 'rumaq_app cannot disable row security on a table' \
        "SET SESSION AUTHORIZATION rumaq_app; ALTER TABLE app.bootstrap_probe DISABLE ROW LEVEL SECURITY"
    expect '42501' 'rumaq_app cannot switch row security off' \
        "SET SESSION AUTHORIZATION rumaq_app; SET row_security = off; SELECT count(*) FROM app.bootstrap_probe"
    expect '42501' 'rumaq_app cannot become the migrator' \
        "SET SESSION AUTHORIZATION rumaq_app; SET ROLE rumaq_migrator"
    expect '42501' 'rumaq_readonly cannot read private' \
        "SET SESSION AUTHORIZATION rumaq_readonly; SELECT count(*) FROM private.bootstrap_probe"
    expect '0' 'rumaq_readonly reads a granted app table (the positive control)' \
        "SET SESSION AUTHORIZATION rumaq_readonly; SELECT count(*) FROM app.bootstrap_probe"
    expect '42501' 'rumaq_readonly cannot write' \
        "SET SESSION AUTHORIZATION rumaq_readonly; INSERT INTO app.bootstrap_probe VALUES (2, 'y')"

    expect '' 'the probe tables are dropped' \
        "DROP TABLE app.bootstrap_probe; DROP TABLE private.bootstrap_probe"
}

# snapshot — one digest of every catalogue row the file is responsible for.
snapshot() {
    {
        q -At -c "SELECT rolname, rolsuper, rolinherit, rolcreaterole, rolcreatedb, rolcanlogin, rolreplication, rolbypassrls, rolconnlimit FROM pg_roles WHERE rolname LIKE 'rumaq\_%' ORDER BY rolname"
        q -d rumaq -At -c "SELECT datname, pg_get_userbyid(datdba), datacl, pg_encoding_to_char(encoding) FROM pg_database WHERE datname = 'rumaq'"
        q -d rumaq -At -c "SELECT nspname, pg_get_userbyid(nspowner), nspacl FROM pg_namespace WHERE nspname IN ('app', 'private', 'public') ORDER BY nspname"
        q -d rumaq -At -c "SELECT extname, extversion FROM pg_extension ORDER BY extname"
        q -d rumaq -At -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname IN ('app', 'private')"
    } | sha256sum | cut -d' ' -f1
}

# --- 1. the runbook's run, then the shape ------------------------------------
q -f "$BOOTSTRAP" >/dev/null
shape

# --- 2. a second run changes nothing ----------------------------------------
before="$(snapshot)"
q -f "$BOOTSTRAP" >/dev/null
shape
after="$(snapshot)"
[ "$before" = "$after" ] || fail 'a second run of the bootstrap changed the cluster'

# --- 3. the assertions are not vacuous: a wrong privilege fails them ---------
q -d rumaq -c 'GRANT USAGE ON SCHEMA private TO rumaq_readonly' >/dev/null
if (shape) >/dev/null 2>&1; then
    fail 'rumaq_readonly could read private and the assertions still passed'
fi
# ... and the file removes it again on its next run.
q -f "$BOOTSTRAP" >/dev/null
shape

q -d rumaq -c 'GRANT CREATE ON DATABASE rumaq TO rumaq_app' >/dev/null
if (shape) >/dev/null 2>&1; then
    fail 'rumaq_app could create a schema in the database and the assertions still passed'
fi
# ... and the file removes it again on its next run.
q -f "$BOOTSTRAP" >/dev/null
shape

q -d rumaq -c 'GRANT rumaq_migrator TO rumaq_app' >/dev/null
if (shape) >/dev/null 2>&1; then
    fail 'rumaq_app could become the migrator and the assertions still passed'
fi
q -d rumaq -c 'REVOKE rumaq_migrator FROM rumaq_app' >/dev/null

# --- 4. a broken file must fail the run -------------------------------------
printf 'SELECT 1;\nSELEC 1;\n' >/tmp/broken.sql
if q -f /tmp/broken.sql >/dev/null 2>&1; then
    fail 'a broken file applied: ON_ERROR_STOP is not in effect'
fi

printf 'rumaq-db-container: OK\n'
CONTAINER
