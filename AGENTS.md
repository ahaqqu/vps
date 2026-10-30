# AGENTS.md — working on the VPS configuration

This repository is the single writer for the shared box (`62.83.35.220`). One
directory per app (`homepage/`, `gunbatte/`, `rumaq/`, `kajianq/`), plus
`host/` for files more than one app depends on and `ops/` for the shared
doctor. A merged pull request is the deploy: a root-owned applier fetches
`main` on a timer and installs the rendered files as one transaction.

Read first: `README.md`, `docs/ACCESS.md`, `docs/DEPLOY.md`,
`docs/RESOURCES.md`, and `runbook/BOOTSTRAP.md` (bootstrap and cutover).

## Do

- **Read before editing:** `README.md`, `docs/ACCESS.md`, `docs/DEPLOY.md`,
  `docs/RESOURCES.md`, `runbook/BOOTSTRAP.md`, and the app's `manifest`, units
  and nginx source.
- **Put host config in a manifest row**, with its tests and docs in the same
  PR — never in an ad-hoc script, a copy under an app repository, or a live
  edit.
- **Run the gates:** `bash tests/run.sh`, `bin/check-secrets`, `bin/plan`; use
  `bin/apply --dry-run` when the installed posture matters, and the container
  gates when nginx, sudoers, logrotate or packages change.
- **Use the app's own deploy identity** and `sudo -n /usr/local/sbin/vps-deploy
  <app>`. For service control use only
  `vps-deploy <app> start|stop|restart|status`, limited to the `.service` units
  in that app's contract.
- **Remove a live file with a hash-pinned `retire|<path>|<sha256>` row**; use
  `once`/`once-render` only for genuinely install-once files (certbot's TLS
  files are the example).
- **Keep `/var/lib/vps/repo`** root-owned, clean, `main`-only,
  fast-forward-only and symlink-free.
- **Keep secrets in root-only env files** created by the owner; commit only
  `*.example` templates with `CHANGE_ME`, and confirm `bin/check-secrets`.
- **Reconcile break-glass changes here** in the same session that you make
  them.
- **After merge, verify** with `vps-apply --status`,
  `journalctl -u vps-apply.service`, `/srv/vps-ops/doctor.sh` and the app's
  live URL.
- **Open a PR and let review and CI finish**; the owner or the manager acting
  with the owner's authority merges it.

## Don't

- **Don't edit the live box by hand** for a configuration change: no direct
  edits to `/etc/nginx`, systemd units/timers, `/etc/sudoers.d`, logrotate,
  `/srv/vps-ops`, `/srv/vps-incoming` or an app tree.
- **Don't add a second writer** — no bootstrap/apply/rsync/copy path other than
  the applier and the project's `vps-deploy` contract, and never run project
  scripts as root.
- **Don't widen a grant** to make a deploy work: no raw `systemctl`, `nginx`,
  `certbot` or shared-identity command outside the app's sudoers fragment.
- **Don't put secrets, private keys, env values or host config in an app
  repository.**
- **Don't delete or overwrite a live file outside a manifest row** — no
  unpinned `rm`, and no `retire|` without the exact current hash.
- **Don't add a timer to a service verb** or grant a timer; timers are refused
  on purpose.
- **Don't skip review or CI because branch protection is absent** — that
  absence is an accepted risk, not permission.
- **Don't run `bin/bootstrap` or `bin/apply` as a routine change**; bootstrap is
  the one-time owner step, and apply is root-only.
- **Don't “fix forward” by hand after a red apply or doctor**; the apply rolls
  back, and the fix belongs in the manifest.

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
