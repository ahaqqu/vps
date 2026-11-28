# APPLIER — how a merged change reaches the box

The root applier is the only writer of the host files this repository declares.
It runs from `/var/lib/vps/repo` on `main`, renders and validates every
candidate, and installs the difference as one journaled transaction. It never
runs an app deploy; [`vps-deploy`](DEPLOY.md) never writes `/etc`.

## Entry points

| Entry point | What it does |
| --- | --- |
| `/usr/local/sbin/vps-apply` | guarded root wrapper: refuses unless root, and unless the checkout is root-owned and group/other read-only; then execs `bin/apply` |
| `vps-apply.service` | oneshot, `User=root`, runs the wrapper once |
| `vps-apply.timer` | `OnBootSec=2min`, `OnCalendar=*:0/15`, `Persistent=true` — a missed tick is caught up |
| `bin/apply` | guard → render → validate → plan → install (transaction) or `--dry-run`/`--check`/`--rollback`/`--status` |
| `bin/bootstrap` | the one-time owner step that installs the wrapper and unit, records the protection decision, and runs the first apply through systemd ([BOOTSTRAP](../runbook/BOOTSTRAP.md)) |
| `bin/plan` | renders a checkout with example values and prints the plan/diff CI posts on a pull request |
| `bin/check-secrets` | fails on a secret-shaped file or value |

## The root-checkout guard

The wrapper checks ownership before it executes any repository code; `bin/apply`
re-checks the whole tree (`verify_checkout`) as its first guard. The applier:

- requires a clean checkout on `main`, fetches, fast-forwards a
  checkout that is merely behind, and refuses a diverged one. A local commit
  `origin/main` does not have is refused, never merged;
- reads manifests and source bytes with `git cat-file` from the verified
  `HEAD`; an untracked, ignored, symlinked or gitlink source is refused;
- refuses a checkout that is not root-owned or is group/world-writable.

Branch protection is a recorded decision: the applier and `bin/bootstrap` probe
the repository and refuse to arm the timer unless the probe answers `enforced`,
or the operator passed `--accept-unprotected`. The decision is recorded in
`/var/lib/vps/protection`, printed by `--status`; [ACCESS](ACCESS.md) states the risk.

## Manifest rows

Each project directory has one `manifest` — its entire contract. This document
defines the grammar; `bin/lib/manifest.sh` implements it and `bin/plan` prints
the rows the applier reads. One directive per line, `|`-separated, no spaces
inside a field; blank lines and `#` comments are ignored.

| Directive | Fields | Meaning |
| --- | --- | --- |
| `project` | name | first line; must equal the directory name |
| `env` | absolute path | root-only env file checked every pass (`root:root`, `0600` or tighter) and sourced for render values |
| `env_example` | relative path | placeholder template `bin/plan` renders with |
| `requires` | `VAR...` | variables the env must define; missing, multi-line or `CHANGE_ME` refuses the pass |
| `artifact` | kind, source, destination, owner, group, mode, validator | one installed file |
| `dir` | path, owner, group, mode | ensure a directory and its metadata; never removed by the applied-set diff |
| `retire` | absolute path, sha256 | delete one named file the applier never installed, only while its bytes match the pin |
| `deploy_exec` | absolute path | an executable the project's deploy ships, tolerated by `systemd-analyze` |
| `enable`, `enable_now`, `disable_now`, `reset_failed` | unit | systemctl action after a successful install; `enable_now` also starts; `disable_now` disables and stops an active unit, then remains a no-op while paused |

Artifact kinds: `config` (verbatim, rewritten when bytes change), `render`
(placeholders substituted), `link` (symlink; mode `-`, validator `none`),
`once` (installed only when absent, never rewritten or removed — a later writer
owns it), `once-render` (`once` whose placeholders render on the first install),
`sudoers` (verbatim, gated by `visudo -cf`).

Validators are `nginx`, `systemd`, `logrotate`, `sudoers`, `shell`, `postgres`,
`journald`, `deploy`. The validator is derived from the destination, not chosen
by the row: `/etc/nginx` → nginx, `/etc/systemd/system` → systemd,
`/etc/systemd/journald.conf.d` → journald, `/etc/logrotate.d` → logrotate,
`/etc/sudoers.d` → sudoers, `/etc/postgresql` → postgres, `/etc/vps/deploy` →
deploy, `/usr/local/sbin` → shell. `none` is valid only on a `link` row.

A file destination's basename must carry the project name; only `host/` and
`ops/` may install a shared basename. A `dir` row must fall inside the project's
directory namespace (`bin/lib/manifest.sh`), so no row can chmod `/etc` or
another app's tree; mode is the form `stat -c %a` prints (`644`, not `0644`).

## Validation, transaction, rollback

Every candidate is rendered and validated before install; one failure refuses the
transaction, including the artifacts that passed.

- `nginx -t` on the rendered site through the wrapper `bin/lib/nginx.sh` emits.
  It names the worker user because `nginx -t` chowns every configured temp path
  to the user it would run as (the compile-time default — `nobody` on Debian —
  when unnamed), and keeps its own five temp paths under a scratch prefix, so
  validation never touches `/var/lib/nginx`.
- `systemd-analyze verify` on the units with parse warnings promoted to failures
  (an `Exec*` typo naming no installed, allowlisted or `deploy_exec` command fails).
- `logrotate --debug` on the stanza. A `su` directive is checked for shape and
  for both accounts existing, then rewritten to `su root root` only in the copy
  `--debug` reads (the unit has `NoNewPrivileges=yes`, so logrotate cannot
  switch identity); the installed stanza keeps the original line.
- `visudo -cf` on every sudoers fragment, and on the installed sudoers tree
  after a grant change; `bash -n` plus shellcheck on scripts.
- The Postgres server's own `--describe-config` list for the posture drop-in,
  and a strict grammar for journald (systemd has no config-test mode for it).
- The deploy grammar in `vps/lib/vps-deploy-config.sh` for a deploy contract.

Install is one transaction. Changed files are journaled with their previous
bytes before replacement; the journal and previous bytes are fsynced before the
rename and the directory after it, so a power loss cannot leave a renamed file
behind an unflushed record. Every write is a same-directory temp file plus a
rename. Any failure during install or the service reload restores everything —
files, removals, directory metadata, the enabled/active state the pass changed,
and the applied-set snapshot — and records the transaction as `rolled_back`.
`vps-apply --rollback` restores the last applied transaction and refuses to roll
an older one back over a newer unrecovered one. A transaction left `applying` by
a crash is rolled back by the next pass before it applies.

A pass restarts nothing unchanged: an unchanged tree writes no installed file, opens no
transaction and reloads no service; it records `last_pass`. A changed path
triggers `daemon-reload`, `nginx -t && reload`, or the one Postgres/journald restart.

## once, dir, retire

- **`once`/`once-render`** belong to their later writer after the first install
  (certbot for the live site files; [RESOURCES § Shared rules](RESOURCES.md#shared-rules)).
  Removing the row stops managing the file; it never deletes it.
- **`dir`** ensures a directory's owner/group/mode every pass and is never
  removed by the applied-set diff (it may hold state).
- **`retire`** removes one file the applier never installed, from the project's
  retired namespace, only while its sha256 matches the pin. A mismatch refuses
  the pass before anything is written; a match is journaled with its bytes so
  `--rollback` restores it; a missing file is a no-op, so the row stays as a
  standing guard, and every sudoers change re-runs `visudo -cf` on the tree.

The applied set is authoritative: a `file`/`link` destination in `applied.tsv`
that the manifest does not declare is removed and journaled; an undeclared
`enable`/`enable_now` unit is disabled; a unit explicitly declared `disable_now` is instead disabled **and stopped**, with its prior enabled/active state journaled for rollback; `dir`/`once` are exempt.

## Env rendering and redaction

Placeholders are `__VAR__`; values come only from the project's root-only env
file (`root:root`, `0600` or tighter, no setuid bits). A missing, loose or
unreadable env file, a missing required variable, a multi-line value or a
leftover `CHANGE_ME` refuses the pass. The journal records paths, actions and
pre-states, never values; validator output passes through `redact_values`.

## CI gates

| Gate (job) | What it proves |
| --- | --- |
| `shellcheck` | every shell script parses and passes lint |
| `applier tests` | `bash tests/run.sh`: guard, render, validation, transaction, rollback, recovery, secret, plan, retire, deploy-helper and docs invariants on fixture trees; then `sudo bash tests/vps-deploy-root.test.sh` for the root-owned rollback path |
| `config validation` | `tests/verify-units.sh` (every shipped unit through the applier's own defect and residual/tolerance rules, plus a non-tolerated-command control), `tests/config-container.sh` (real `visudo`/`logrotate` in a Debian 12 container with failing negative controls), `tests/nginx-container.sh` (`nginx -t` on each rendered site), `tests/rumaq-db-container.sh` (RumaQ's one-time database bootstrap on a throwaway `pgvector/pgvector:0.8.0-pg17-trixie` cluster: idempotent, privilege shape), `bin/check-secrets` |
| `plan` | `bin/plan --repo head --base base` posts the rendered diff and artifact/directory add/remove summary on the pull request; posting is cosmetic, the render is the gate |

## State and status

`/var/lib/vps/` is the evidence: one directory per transaction with its
`journal` and `previous/` bytes, `applied` (the commit), `applied.tsv` (the
installed set), `last_pass` and `protection`. `vps-apply --status` prints the
transactions, applied commit and artifacts; the log is `journalctl -u vps-apply.service`.
