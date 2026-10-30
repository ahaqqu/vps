# AGENTS.md — working on the VPS configuration

This repository is the single writer for the shared box (`62.83.35.220`). One
directory per app (`homepage/`, `gunbatte/`, `rumaq/`, `kajianq/`), plus
`host/` for files more than one app depends on and `ops/` for the shared
doctor. A merged pull request is the deploy: a root-owned applier fetches
`main` on a timer and installs the rendered files as one transaction.

Read first: `README.md`, `docs/ACCESS.md`, `docs/DEPLOY.md`,
`docs/RESOURCES.md`, and `runbook/BOOTSTRAP.md` (bootstrap and cutover).

## Hard rules

- **Never edit the live box by hand for a configuration change.** No direct
  edits to `/etc/nginx`, systemd units/timers, `/etc/sudoers.d`, logrotate,
  applier files or app trees. Break-glass repair is allowed only to restore
  service, and the same change must be reconciled here in the same session.
- **One writer.** The applier runs as root from `/var/lib/vps/repo`; do not add
  a second bootstrap/apply/copy path, and do not run project scripts as root.
  The checkout must stay root-owned, clean, `main`-only, fast-forward-only,
  and symlink-free (`require_checkout_ownership`/`verify_checkout`).
- **Everything host-level is a manifest row.** Read the app's `manifest` and
  the row grammar before adding a file. Use `bin/plan` and the test suite:
  `bash tests/run.sh`, `bin/check-secrets`, `bin/plan`. Render with
  `bin/apply --dry-run` when you need the exact installed bytes.
- **Secrets never enter the repository.** Root-only env files are created by
  the owner; templates are `*.example` with `CHANGE_ME`. The applier refuses a
  missing or loose env file. Do not print, copy or commit `/etc/*/*.env`.
- **Identities are per app:** `homepage-deploy`, `gunbatte-deploy`,
  `rumaq-deploy`, and the frozen legacy `kajianq-deploy`. Each repository's
  key reaches only its own identity; the grants are the app's
  `sudoers/<identity>` fragment. Never widen a grant to make a deploy work.
- **Service operations are bounded.** After the service-verb change, an
  identity may run only
  `sudo -n /usr/local/sbin/vps-deploy <app> start|stop|restart|status` on the
  `.service` units in its contract. Timers are refused, as are apps with no
  units (homepage). A raw `systemctl` grant is a regression.
- **Review still applies.** Branch protection is not enforced on this
  repository (accepted risk); that is not permission to skip the review or CI.
  A PR is merged by the owner or the manager acting with the owner's authority.

## Changing an app contract

1. Read the app's `manifest`, its units and nginx source, `docs/ACCESS.md`
   (identity/commands) and `docs/DEPLOY.md` (artifact/swap/health contract).
2. Edit the source file, the manifest row, the tests and the docs together.
3. Run `bash tests/run.sh`, `bin/check-secrets`, `bin/plan`; for an installed
   posture change also `bin/apply --dry-run`.
4. Open a PR. After merge the timer applies it; verify with
   `/usr/local/sbin/vps-apply --status`, `journalctl -u vps-apply.service`,
   `/srv/vps-ops/doctor.sh` and the app's live URL.
5. A failed apply rolls back its journaled changes. Do not “fix forward” by
   hand on the box; fix the manifest and let the next apply converge.

## Deploying an app

The app repository owns its build and artifact. It uploads
`/srv/vps-incoming/<app>.tar.gz` as its own identity, then runs
`sudo -n /usr/local/sbin/vps-deploy <app>`; the helper verifies the artifact,
swaps the tree, restarts health-gated units, publishes and rolls back on
failure. `docs/DEPLOY.md` is the contract; `docs/ACCESS.md` maps repository →
identity → command. The app repositories' `AGENTS.md` point here.
