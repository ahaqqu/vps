# vps — every host configuration file, changed only by pull request

This repository is the single home for the VPS's configuration: each project's
reverse-proxy site, systemd units and timers, log rotation, database posture,
privilege grants and environment templates. One directory per project, plus
`host/` for files more than one project depends on.

A root-owned applier on the box fetches this repository's protected branch on a
timer, validates what it finds, and installs it as one transaction. **A merged
pull request is the deploy.** After the one-time bootstrap there is no `sudo`
step between an approved change and the live host; `vps-deploy` is the only
*privileged* writer of an app tree, and the tree owners that still exist are
listed in `docs/ACCESS.md`.

## Status — phase 2 applied

- **The applier is installed and the timer is armed.** It owns
  `/var/lib/vps/repo`, fetches `main`, and installs every manifest row in one
  journaled transaction. A merged PR is the deploy.
- **homepage, gunbatte and rumaq-scraper's host configuration is installed
  from here** — nginx sites, units and timers, logrotate, sudoers fragments,
  deploy contracts and the directories they need. KajianQ's set is
  byte-identical and untouched (`kajianq/README.md`).
- **Their deploys are switched.** Homepage, gunbatte and RumaQ upload as
  `homepage-deploy`, `gunbatte-deploy` and `rumaq-deploy` and run
  `vps-deploy <app>`; the old shared key lines are gone from
  `kajianq-deploy`.
- **The retired RumaQ grant is gone.** `/etc/sudoers.d/rumaq-scraper-deploy`,
  which granted the shared `kajianq-deploy` six root commands, was removed by
  a hash-pinned `retire|` row. `docs/ACCESS.md` names what it granted. RumaQ's
  ingest-url helper and separate `render.env` are retired by their own
  hash-pinned rows when this change applies, and the owner moves the live env
  file to `/etc/rumaq/scraper.env` immediately before that pass; the single
  file owns `RUMAQ_INGEST_URL`, and no helper rewrites it. `docs/DEPLOY.md`
  names the cutover.
- KajianQ's `provision/vps/` path is **frozen**, not retired: it is still the
  deploy's drift baseline and still deploys through the legacy
  `kajianq-deploy` grant. Its switch to `vps-deploy` is phase 3 (KajianQ
  ADR-0065).

## Layout

| Path | What it is |
| --- | --- |
| `kajianq/` | KajianQ's host configuration: `manifest`, nginx site, units and timers, logrotate, Postgres posture, journald retention, the deploy grant, the backup start marker, and `env/*.example` templates |
| `homepage/` | ahaqqu.com: nginx site (install-once), box nginx log rotation, deploy contract, env template |
| `gunbatte/` | GUNBATTE ROYALE: unit, nginx site (install-once), add-only reconcile helper, sudoers, deploy contract |
| `rumaq/` | RumaQ scraper: four units/timer, the single `scraper.env` template, sudoers, deploy contract |
| `ops/` | The shared operational surface: canonical `doctor.sh` installed at `/srv/vps-ops/doctor.sh` |
| `host/` | Configuration shared by more than one project: the box-level nginx log rotation |
| `bin/apply` | The applier: guard → render → validate → plan → install (transaction) or `--dry-run` / `--check` / `--rollback` / `--status` |
| `bin/bootstrap` | The one-time sudo step that installs the applier and arms the timer |
| `bin/plan` | Renders a checkout with example values and prints a plan/diff — what CI posts on a pull request |
| `bin/check-secrets` | Fails when a secret-shaped file or value is committed |
| `vps/` | The applier's own wrapper/unit/timer, the `vps-deploy` helper and its shared config grammar, the deploy identities, and the deploy contract's shared directories |
| `docs/` | `ACCESS.md` (identities), `RESOURCES.md` (inventory with owners), `DEPLOY.md` (the one deploy contract) |
| `tests/` | The fixture-driven applier suite, the `vps-deploy` tests, the docs-consistency and secret gates, and the container gates for `nginx -t`, sudoers and logrotate |
| `runbook/BOOTSTRAP.md` | The owner's one-time runbook, including the rollback drill |
| `CODEOWNERS` | Review routing — one route per project directory |

### Manifest rows

Each project's `manifest` is its entire contract: which file goes where, with
which owner/group/mode, how placeholders render, and which validator gates it.
The canonical field-by-field reference — every directive, kind, validator and
the directory namespace each project may write — is
[`kajianq/manifest`](kajianq/manifest). `bin/plan` prints the same rows the
applier reads, so a reviewer sees the set that will be installed.

## How a change reaches the box

1. Open a branch and change the file (and its manifest row if the destination,
   ownership or mode changes).
2. CI validates: shellcheck, the applier test suite, `nginx -t` on the rendered
   site in a container, real `systemd-analyze`/`visudo`/`logrotate` on the real
   files, a secret scan, and a rendered plan/diff posted on the pull request.
3. Review, with the route in `CODEOWNERS` that owns the touched directory.
4. Merge to the protected branch.
5. The applier's timer fetches the branch within its interval, re-renders,
   re-validates, and installs the difference as one transaction. An unchanged
   repository is a no-op pass.

## What the applier guarantees

- **Refuses anything not merged onto the protected branch.** It requires a clean
  checkout on `main`, fetches, and refuses a local commit that `origin/main`
  does not have. A checkout that is merely behind is fast-forwarded; a diverged
  one is refused, never merged. A dirty tree is refused before any write.
- **Renders from root-only env files.** Placeholders are substituted from files
  such as `/etc/kajianq/proxy.env` (root-owned, mode 0600). A token with no value
  is a refusal, never an installed config with `__TOKEN__` in it. The journal
  records paths, actions and pre-states, never a rendered value; the values are
  also replaced with `<redacted>` in any validator output the applier prints.
- **Validates before installing.** Every candidate is rendered and validated
  first: `nginx -t` on the rendered site, `systemd-analyze verify` on the units
  (parse warnings promoted to failures; an `Exec*` typo names a command the
  transaction does not install, so it fails), `logrotate --debug`, `visudo -cf`,
  `bash -n` plus shellcheck, the Postgres server's own `--describe-config`
  parameter list, and a strict grammar check for journald (systemd offers no
  config-test mode for it). A logrotate `su` directive is validated separately —
  its shape, and that both accounts exist — and rewritten to a `su root root`
  no-op in the copy `--debug` reads: the unit's `NoNewPrivileges=yes` leaves
  logrotate no `CAP_SETUID` to switch identity with, while the directive itself
  stays in the copy because its flag is what permits rotating in a directory
  root does not exclusively own. The installed stanza keeps the original line.
  The validator is derived from the destination, so a row cannot pick `none`. A
  single failure refuses the whole transaction, including the artifacts that
  passed.
- **Installs atomically and rolls back.** Changed files are journaled with their
  previous bytes before replacement, and the journal and previous bytes are
  fsynced before the rename and the directory after it, so a power loss cannot
  leave a renamed file behind an unflushed record. Every write is a
  same-directory temp file plus a rename, and any failure during install or the
  service reload restores everything — including files a merged removal took
  away and the enabled/active state of the units the pass changed — and records
  the transaction as rolled back. A transaction left `applying` by a crash is
  recovered before anything else: the next pass rolls it back before applying,
  and `--rollback` refuses rather than roll back an older transaction over a
  newer unrecovered one.
- **Restarts nothing unchanged.** A timer pass over an unchanged tree writes no
  file except `last_pass`, creates no transaction and reloads no service. Only a
  changed path triggers `daemon-reload`, `nginx -t && reload`, or the one
  Postgres/journald restart its config needs.
- **Converges additions and removals.** The applied set (`applied.tsv`) is read
  back on every pass: a manifest row that disappeared, or a destination that
  moved, is removed on the box and journaled for rollback — including disabling a
  unit whose enable row was deleted. Two kinds are deliberately exempt:
  `once` files belong to certbot/the operator after the first install, and a
  `dir` may hold state; removing their row stops managing it but never deletes
  it.
- **Retires a named legacy file only on exact bytes.** A `retire|` row removes
  one file the applier never installed (RumaQ's old sudoers grant is the one
  today) only while its sha256 still matches the pinned hash; a mismatch refuses
  the whole pass before anything is written, a match is journaled with its bytes
  so `--rollback` restores it, and `visudo -cf` re-checks the installed grant
  tree afterwards. A missing file is a no-op, so the row is a standing guard
  against the old installer being re-run.
- **Installs the reviewed commit, not the checkout.** The manifest and artifact
  bytes are read with `git cat-file` from the verified `HEAD`; a manifest or
  source that is not a tracked regular file at that commit (untracked, ignored,
  a symlink, a gitlink) is refused. The checkout must be root-owned and not
  group/world-writable. The installed `vps-apply` wrapper is the guarded root
  entry point: it performs that ownership check before it execs any repository
  code, and `verify_checkout` re-checks the whole tree as the applier's first
  guard.

The evidence is in `/var/lib/vps/` on the box: one directory per transaction
with its journal and previous state, an `applied` record naming the commit, and
`last_pass` for no-op passes. `vps-apply --status` prints it.

## The deploy path — `vps-deploy <app>`

Host files are the applier's business; an app's own tree is `vps-deploy`'s.
The helper is installed by the applier as `/usr/local/sbin/vps-deploy` and
each app repository has its **own** deploy identity (`homepage-deploy`,
`gunbatte-deploy`, `rumaq-deploy`; `kajianq-deploy` stays frozen for phase 3).
An identity may run only its own `vps-deploy <app>` (deploy and `--rollback`),
the four bounded service verbs for its own units, and the two read-only doctor
diagnostics, through its own sudoers fragment. The
repository-to-identity/key mapping is in `docs/ACCESS.md`. It reads a root-only `/etc/vps/deploy/<app>.conf`,
verifies the uploaded artifact (ownership, mode, size, no traversal/symlinks),
creates a fresh root-owned staging tree on the target's filesystem after
checking the tar table's unpacked total and the free space, swaps the target,
preserves declared state paths, restarts the app's units, starts the declared
health unit or checks the health URL (never a shell command), and on failure
swaps back and restarts. `--rollback` restores the previous tree.

The same grant carries four service verbs — `start`, `stop`, `restart` and
`status` — that act only on the `.service` units the root-installed contract
declares. A `.timer` is refused, so RumaQ's live timer is never controllable
this way; an app with no units (homepage) refuses every verb; `status` is
read-only and exits 0 when it queried the unit, even if inactive. Ingress and
host configuration changes remain PR-only in this repository and reach the box
through the root applier.

The full contract, per-app values and the shared Bun/Chromium/Postgres rules are
in `docs/DEPLOY.md`. The helper never writes `/etc`; the applier never runs an
app deploy.


## Security boundary — read this before granting anyone write access

Merge rights to this repository equal control of the box's web tier: the applier
runs as root and installs whatever the protected branch says, including the
sudoers grant and the units. Review is the load-bearing control; validation and
rollback bound accidents, not a malicious merge.

What is enforced versus review-enforced is stated precisely in
`docs/ACCESS.md` and `docs/DEPLOY.md`. Enforced: one identity per app, each
sudoers fragment naming one account and one `vps-deploy <app>` (with its four
bounded service verbs); a root-only config; an artifact owned by the contract's
`upload_user`; the path denylist; the root-created staging tree. Review-enforced:
which file a manifest row targets and the owner/mode it declares. The helper is
the only writer of a deployed tree whose contract declares `root:root` (the
homepage target is one; the applier converges an existing legacy `2775`
directory on the first apply), and a service identity still owns its own state
directory.

- `CODEOWNERS` routes each directory to its reviewer (KajianQ's configuration
  to the KajianQ maintainer, shared files and the applier to the host owner).
  One maintainer holds every route today.
- The repository is private, and the deploy key on the box is **read-only**.
- **Branch protection is a recorded decision, not an assumption**: GitHub
  refuses protection/rulesets for a private repository on the account's current
  plan (`Upgrade to GitHub Pro`). The applier and `bin/bootstrap` probe the
  repository and refuse to arm the timer unless the probe answers `enforced`,
  or the operator explicitly passed `--accept-unprotected`. Accepting records
  `state=accepted-unprotected` in `/var/lib/vps/protection`, prints what it
  means, and `--status` repeats it. Three ways forward, for the owner to decide:
  1. make the repository public — free protection, at the cost of publishing the
     host's configuration;
  2. pay for GitHub Pro (or move to an org plan with protection) — protection
     with the repository still private;
  3. keep the current plan and accept that merge rights equal root on the box,
     with one writer and the documented rule never to push to `main` directly.
  Until one is chosen, the box stays unarmed: `bin/bootstrap` without a flag
  exits non-zero after printing the three options. The protection claim in the
  decision record is not machine-enforced while option 3 is in force.

## Secrets

Never commit one. The box's real values live in root-only files outside this
repository:

| File | What it holds |
| --- | --- |
| `/etc/kajianq/proxy.env` | domain, TLS certificate/key paths, API upstream the site render needs |
| `/etc/kajianq/api.env` | provider keys, database URL, admin credential |
| `/etc/kajianq/backup.env` | restic repository and password file, database URL |
| `/etc/kajianq/deploy.env` | the deploying machine's ssh target (not on the box) |
| `/etc/homepage/proxy.env` | the homepage domain the site and health check render with |
| `/etc/gunbatte/proxy.env` | game/site hostnames, loopback port, app and web-root paths |
| `/etc/rumaq/scraper.env` | the scraper's single service env: Gemini key, ingest URL and secret, live publish switch |
| `/etc/vps/deploy.key` | the read-only deploy key the applier fetches with |
| `/etc/vps/deploy/*.conf` | per-app deploy contracts (0600 root; read by `vps-deploy`) |

`kajianq/`, `homepage/`, `gunbatte/` and `rumaq/` `env/*.example` are templates
with placeholder values only. CI runs `bin/check-secrets`, which fails on
private keys, known token prefixes, credentialed database URLs, JWTs and
secret-shaped filenames; the applier refuses an env file that is group/other
readable or still contains `CHANGE_ME`.

RumaQ's live secrets are moved from their old path to `/etc/rumaq/scraper.env`
once at cutover, as root, by the owner. The applier never installs or rewrites
an env file, and after the first pass no helper or `render.env` exists to
rewrite the ingest URL; a repair is a root edit of the single file.

## CI gates

| Gate | What it proves |
| --- | --- |
| `shellcheck` | every shell script in the repository parses and passes lint |
| `applier-tests` | the guard, render, validation, transaction, rollback, recovery, secret and plan invariants on a fixture tree; the `once`/`dir`/`deploy` classes; the `vps-deploy` swap, rollback, traversal, ownership, unknown-app and service-verb cases; docs consistency |
| `config` | every unit parses under a real `systemd-analyze` in an isolated root, every sudoers fragment and logrotate file passes the box's own `visudo`/`logrotate` in a Debian 12 container (each with a failing negative control), every nginx template renders and passes `nginx -t`, and no secret is committed |
| `plan` (pull requests) | the rendered diff and artifact/directory add/remove summary posted on the PR |

## Bootstrap and rollback

`runbook/BOOTSTRAP.md` is written to be followed literally, once: deploy key,
pinned host key, clone, bootstrap, verification, rollback drill. The drill is
`vps-apply --rollback` (stop the timer first), verify the previous state, then
`vps-apply` again and restart the timer.
