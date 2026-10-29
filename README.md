# vps — every host configuration file, changed only by pull request

This repository is the single home for the VPS's configuration: each project's
reverse-proxy site, systemd units and timers, log rotation, database posture,
privilege grants and environment templates. One directory per project, plus
`host/` for files more than one project depends on.

A root-owned applier on the box fetches this repository's protected branch on a
timer, validates what it finds, and installs it as one transaction. **A merged
pull request is the deploy.** After the one-time bootstrap there is no `sudo`
step between an approved change and the live host, and there is no second writer.

## Status — phase 1, not yet switched over

- KajianQ's host configuration has been migrated here (byte-identical, see
  `kajianq/README.md`). Nothing else has moved yet.
- **The applier is not installed on production.** The owner runs
  `runbook/BOOTSTRAP.md` once, deliberately, when ready. Until then nothing in
  this repository touches the box.
- KajianQ's `provision/vps/` path is **frozen**, not retired: it is still the
  deploy's drift baseline. The switchover retires it and removes the second
  writer (KajianQ ADR-0065, phase 2).

## Layout

| Path | What it is |
| --- | --- |
| `kajianq/` | KajianQ's host configuration: `manifest`, nginx site, units and timers, logrotate, Postgres posture, journald retention, the deploy grant, the backup start marker, and `env/*.example` templates |
| `host/` | Configuration shared by more than one project (empty in phase 1) |
| `bin/apply` | The applier: guard → render → validate → plan → install (transaction) or `--dry-run` / `--check` / `--rollback` / `--status` |
| `bin/bootstrap` | The one-time sudo step that installs the applier and arms the timer |
| `bin/plan` | Renders a checkout with example values and prints a plan/diff — what CI posts on a pull request |
| `bin/check-secrets` | Fails when a secret-shaped file or value is committed |
| `vps/` | The applier's own wrapper, unit and timer, declared in `vps/manifest` so a PR edit to them applies like any other change |
| `tests/` | The applier's fixture-driven test suite, plus the container gates for `nginx -t`, the grant and logrotate |
| `runbook/BOOTSTRAP.md` | The owner's one-time runbook, including the rollback drill |
| `CODEOWNERS` | Review routing — see "Security boundary" below |

Each project's `manifest` is its entire contract: which file goes where, with
which owner/group/mode, how placeholders render, and which validator gates it.
The applier reads no other list, so the set a reviewer sees is the set installed.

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
  config-test mode for it). The validator is derived from the destination, so a
  row cannot pick `none`. A single failure refuses the whole transaction,
  including the artifacts that passed.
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
  unit whose enable row was deleted.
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

## Security boundary — read this before granting anyone write access

Merge rights to this repository equal control of the box's web tier: the applier
runs as root and installs whatever the protected branch says, including the
sudoers grant and the units. Review is the load-bearing control; validation and
rollback bound accidents, not a malicious merge.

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
| `/etc/vps/deploy.key` | the read-only deploy key the applier fetches with |

`kajianq/env/*.example` are templates with placeholder values only. CI runs
`bin/check-secrets`, which fails on private keys, known token prefixes,
credentialed database URLs, JWTs and secret-shaped filenames.

## CI gates

| Gate | What it proves |
| --- | --- |
| `shellcheck` | every shell script in the repository parses and passes lint |
| `applier-tests` | the guard, render, validation, transaction, rollback, recovery, secret and plan invariants on a fixture tree |
| `config` | every unit parses under a real `systemd-analyze` in an isolated root, the grant and logrotate files pass the box's own `visudo`/`logrotate` in a Debian 12 container (each with a failing negative control), the rendered site passes `nginx -t`, and no secret is committed |
| `plan` (pull requests) | the rendered diff and artifact add/remove summary posted on the PR |

## Bootstrap and rollback

`runbook/BOOTSTRAP.md` is written to be followed literally, once: deploy key,
pinned host key, clone, bootstrap, verification, rollback drill. The drill is
`vps-apply --rollback` (stop the timer first), verify the previous state, then
`vps-apply` again and restart the timer.
