-- rumaq/postgres/bootstrap.sql — the RumaQ v2 database, created once by the
-- owner. Runbook input, never an artifact: the applier has no SQL verb. Run it
-- as the `postgres` superuser exactly as runbook/BOOTSTRAP.md § 10 does:
--
--   sudo -u postgres psql -X -v ON_ERROR_STOP=1 \
--     -f /var/lib/vps/repo/rumaq/postgres/bootstrap.sql
--
-- `vector` is not a trusted extension, so only a superuser can create it.
-- Every statement is idempotent: a second run changes nothing. A database or
-- schema privilege line is re-asserted, so a grant made by hand is removed
-- again; the five role attributes below are re-asserted the same way; a
-- password, a connection limit and a membership are left alone.
--
-- No password is in this file and none is read here. The roles are created
-- without one, and the owner sets each with psql's \password, which prompts
-- without echoing: a password never enters a file, a shell history entry or a
-- process argument list.
--
-- The file names only its own three roles and the `rumaq` database: no cluster
-- setting, no restart, and neither the `kajianq` database nor its role.
-- The contract with RumaQ (ahaqqu/RumaQ #763; the names must match exactly):
--   rumaq_migrator  runs the migrations: owns the `app` and `private` schemas
--                   and may create anything inside them. Not a superuser; it
--                   owns neither the database nor any CREATE on it, so it can
--                   add no schema and cannot rename or drop the database.
--   rumaq_app       the application: no DDL anywhere, cannot bypass row
--                   security, owns no table, cannot become another role.
--   rumaq_readonly  reports and the restore drill: `app` only, never `private`.
--   public          stays empty: no role inherits CREATE there through PUBLIC.
-- Grants on tables belong to the migrations, which run as rumaq_migrator.

\set ON_ERROR_STOP on

-- Refuse before changing anything when this session cannot do the whole file.
DO $$
BEGIN
    IF current_setting('is_superuser') <> 'on' THEN
        RAISE EXCEPTION 'bootstrap.sql: connect as a superuser; vector is not a trusted extension';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_database d
               WHERE d.datname = 'rumaq'
                 AND d.datdba <> (SELECT oid FROM pg_roles WHERE rolname = 'postgres')) THEN
        RAISE EXCEPTION 'bootstrap.sql: database rumaq exists and is not owned by postgres';
    END IF;
END
$$;

-- --- roles: cluster-wide, LOGIN, least privilege, created without a password --
SELECT 'CREATE ROLE rumaq_migrator LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS'
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rumaq_migrator')
\gexec
SELECT 'CREATE ROLE rumaq_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS'
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rumaq_app')
\gexec
SELECT 'CREATE ROLE rumaq_readonly LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS'
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rumaq_readonly')
\gexec

-- Re-asserted on every run, so a privilege granted by hand is taken back.
-- No PASSWORD clause: an existing password is never replaced.
ALTER ROLE rumaq_migrator LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER ROLE rumaq_app      LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER ROLE rumaq_readonly LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;

-- --- database: owned by the superuser that runs this file --------------------
-- The migrator owns the two schemas, not the database: it cannot add a schema,
-- rename or drop the database. Encoding and locale follow the cluster's
-- template1 (the runbook checks that template1 is UTF8 first).
SELECT 'CREATE DATABASE rumaq OWNER postgres'
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'rumaq')
\gexec

\connect rumaq

-- --- schemas: owned by the migrator, so it alone runs DDL inside them --------
CREATE SCHEMA IF NOT EXISTS app     AUTHORIZATION rumaq_migrator;
CREATE SCHEMA IF NOT EXISTS private AUTHORIZATION rumaq_migrator;
ALTER SCHEMA app     OWNER TO rumaq_migrator;
ALTER SCHEMA private OWNER TO rumaq_migrator;

-- --- extensions, in `app`: vector is not trusted, so this is superuser work --
-- Both live in `app`, where RumaQ's test database puts them, so a session with
-- `search_path = app, private` resolves them the same way in CI and on the box.
CREATE EXTENSION IF NOT EXISTS vector SCHEMA app;
CREATE EXTENSION IF NOT EXISTS pg_trgm SCHEMA app;

-- --- privileges -------------------------------------------------------------
-- Only the three roles may connect: no other role on this cluster (KajianQ's
-- included) inherits CONNECT through PUBLIC. The per-role revoke is what makes
-- the next line the whole database grant — a CONNECT, TEMPORARY or CREATE
-- handed out by hand is taken back on every run, and the GRANT below re-adds
-- exactly CONNECT and TEMPORARY.
REVOKE ALL ON DATABASE rumaq FROM PUBLIC;
REVOKE ALL ON DATABASE rumaq FROM rumaq_migrator, rumaq_app, rumaq_readonly;
GRANT CONNECT, TEMPORARY ON DATABASE rumaq TO rumaq_migrator, rumaq_app, rumaq_readonly;

-- Schema usage is the whole grant for the two non-owner roles. No CREATE, and
-- each re-run takes a CREATE granted by hand back.
REVOKE ALL ON SCHEMA app, private FROM PUBLIC;
GRANT USAGE ON SCHEMA app, private TO rumaq_app;
REVOKE CREATE ON SCHEMA app, private FROM rumaq_app;
GRANT USAGE ON SCHEMA app TO rumaq_readonly;
REVOKE CREATE ON SCHEMA app FROM rumaq_readonly;
REVOKE ALL ON SCHEMA private FROM rumaq_readonly;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- --- what the file produced (the runbook posts this as evidence) ------------
SELECT rolname, rolsuper, rolcreaterole, rolcreatedb, rolcanlogin, rolbypassrls
FROM pg_roles WHERE rolname LIKE 'rumaq\_%' ORDER BY rolname;
SELECT nspname, pg_get_userbyid(nspowner) AS owner
FROM pg_namespace WHERE nspname IN ('app', 'private') ORDER BY nspname;
SELECT extname, extversion FROM pg_extension WHERE extname IN ('vector', 'pg_trgm') ORDER BY extname;
