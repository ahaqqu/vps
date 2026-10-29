# DEPLOY — one contract for every app

The box has one deploy path. A project builds an artifact, uploads it as the
shared deploy identity, and runs one root-installed helper. The helper reads a
root-only config and does the swap; the project never gets a raw `systemctl`,
`rsync` or `/etc` grant. This file is the contract; `docs/RESOURCES.md` is the
inventory and `docs/ACCESS.md` is who may run what.

```
build → upload artifact → vps-deploy <app> → health / rollback
```

## 1. Build

The project builds a self-contained tree and tars its **contents** at the root
(no leading directory):

```sh
# generic shape
tar -czf "$app.tar.gz" -C "$stage" .
```

The artifact is code only. State and revision-pinned caches live outside it or
are named in the config's `preserve` list (gunbatte's `ladder.db`/`replays`,
rumaq's `browsers/`). A build that needs the pinned Bun and Chromium uses the
box versions below, not whatever the laptop has.

## 2. Upload

The only writable upload path is `/srv/vps-incoming/<app>.tar.gz`, group-owned
by `kajianq-deploy` (2775). Upload as the deploy identity; the helper checks the
file's owner, mode and size before opening it.

```sh
rsync -a --partial "$app.tar.gz" deploy@62.83.35.220:/srv/vps-incoming/"$app".tar.gz
```

Never upload into the target tree. The target is root/config-owned and
`vps-deploy` swaps it; a half-uploaded file in the target is exactly what the
swap exists to prevent.

## 3. `vps-deploy <app>`

```sh
ssh deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy gunbatte'
```

The three invocations are `vps-deploy homepage`, `vps-deploy gunbatte` and
`vps-deploy rumaq`; each deploy identity has a grant for its own name only.

What the helper does, in order:

1. **Verify** `/etc/vps/deploy/<app>.conf` is a root-owned regular file (not
   group/other writable) and the artifact is a regular `.tar.gz` owned by
   `upload_user`, within `max_bytes`, with no absolute paths, no `..`, no
   symlinks/hardlinks/devices and no setuid bits.
2. **Unpack** into `<staging_dir>/<app>.incoming` (root-only 0700, same
   filesystem as the target).
3. **Swap** the current target to `<target>.previous`, carry the `preserve`
   paths from it into the new tree, and rename the new tree into place. No
   release/current symlink; downtime is accepted.
4. **Restart** the units the config lists, then wait for them to be active.
5. **Publish** any `publish=<relative>:<absolute>` mapping (gunbatte's
   `website/` to `/srv/gunbatte/website`).
6. **Health** via `health_url` (with optional `health_host`, retried
   `health_retries` times) or `health_command`. On failure it moves the new
   tree aside, carries the preserved state back into the previous tree,
   restores it, restarts and re-publishes, then exits non-zero.

`sudo -n /usr/local/sbin/vps-deploy <app> --rollback` restores
`<target>.previous` and leaves the undone tree at `<target>.failed`.

The helper logs every step to stdout and to the journal
(`logger -t vps-deploy`); `journalctl -t vps-deploy` is the deploy log. It
refuses an unknown app, a config that is not root-installed, an artifact the
configured deploy identity does not own, and any path under `/etc`.

## 4. Health and rollback

Each app's health check must prove the thing that serves users:

| App | Health | Why |
| --- | --- | --- |
| homepage | `http://127.0.0.1/` with `Host: <domain>` | nginx serves the new tree; a 2xx/3xx means the site block and content agree |
| gunbatte | `http://127.0.0.1:8321/ladder` | the game server answers after the restart |
| rumaq | `systemctl start rumaq-scraper-selfcheck.service` | the shipped self-check runs as the service user with the real env — the only proof the nightly job would run |

The self-check is a oneshot, so `systemctl start` returning success is the
result. A failed deploy leaves the previous tree in place and the new tree at
`<target>.failed` (rollback) or in the previous slot (health failure) for
inspection. The applier's journal is under `/var/lib/vps/transactions/`.

## Per-app values

| | homepage | gunbatte | rumaq |
| --- | --- | --- | --- |
| Kind | static | service | service (oneshot health) |
| Service user | `www-data` | `kajianq-deploy` | `rumaq-scraper` |
| Config in repo | `homepage/deploy.conf` | `gunbatte/deploy.conf` | `rumaq/deploy.conf` |
| Installed config | `/etc/vps/deploy/homepage.conf` | `/etc/vps/deploy/gunbatte.conf` | `/etc/vps/deploy/rumaq.conf` |
| Build | static site tree | `make viewer` + `cargo build --release -p gunbatte-server` | Bun bundle + `playwright-core` |
| Artifact | `/srv/vps-incoming/homepage.tar.gz` | `/srv/vps-incoming/gunbatte.tar.gz` | `/srv/vps-incoming/rumaq.tar.gz` |
| Target | `/srv/homepage` | `/home/kajianq-deploy/gunbatte` | `/srv/rumaq-scraper` |
| Staging | `/srv/vps-staging` | `/home/kajianq-deploy/gunbatte.vps-staging` | `/srv/rumaq-scraper.vps-staging` |
| Units restarted | — | `gunbatte.service` | `rumaq-scraper-agent.service` |
| Health | URL + host | `http://127.0.0.1:8321/ladder` | self-check oneshot |
| State dir | — | `/home/kajianq-deploy/gunbatte` | `/var/lib/rumaq-scraper` |
| Preserved | — | `ladder.db replays` | `browsers` |
| Publish | — | `website:/srv/gunbatte/website` | — |
| Limits | static; nginx workers | `MemoryMax=1G CPUQuota=150%` | `MemoryMax=1G CPUQuota=100%` |
| Target owner / mode | `ahaqqu:kajianq-deploy` 2775 | `kajianq-deploy:kajianq-deploy` 755 | `kajianq-deploy:kajianq-deploy` 755 |

The config is installed by the app's manifest as a rendered (`homepage`,
`gunbatte`) or verbatim (`rumaq`) artifact at mode 0600, and validated by the
applier's `deploy` validator before the same file is ever read by the helper.

## Shared resources

### Bun — pinned `/usr/bin/bun`, 1.4.0

RumaQ's `packageManager` and every RumaQ workflow pin **Bun 1.4.0**; the box
runs `/usr/bin/bun` (a distro/host package, not installed by this repository).
An app deploy must build with the same version it will run:

```sh
/usr/bin/bun --version     # must print 1.4.0 for RumaQ
```

The applier does not upgrade Bun. A version change is a host change (owner
session), a CI pin change in the project repo, and a note here in the same
change.

### Chromium — rumaq's revision cache

`playwright-core` ships the browser revision it expects; the RumaQ deploy
installs that revision into `/srv/rumaq-scraper/browsers` (deploy-owned,
`PLAYWRIGHT_BROWSERS_PATH`). The directory is **preserved across swaps** and is
not rebuilt by the host. The systemd units keep the Playwright-required
`MemoryDenyWriteExecute` off; the box package set needs Chromium's shared
libraries (`--install-deps` in the old RumaQ apply.sh) once, before the first
run. That apt step is a root/owner action, not an applier artifact (see
§ Not expressible as a file).

### Postgres — one cluster, one database, loopback only

Postgres 17 + pgvector on `localhost:5432`, database `kajianq`, role
`kajianq`. `listen_addresses = 'localhost'`, no remote connections, no shared
database and no shared credentials (shared rule 5). The API reads its URL from
`/etc/kajianq/api.env`; the applier installs the posture drop-in
`kajianq/postgres/99-kajianq.conf` and restarts Postgres when it changes. No
other app touches Postgres: gunbatte uses SQLite, rumaq has no database.

## Bootstrap order (owner, once)

1. Branch protection on `ahaqqu/vps`, then the root deploy key and pinned host
   key (`runbook/BOOTSTRAP.md`).
2. Create the service account that does not exist yet:
   `sudo useradd --system --home-dir /var/lib/rumaq-scraper --shell /usr/sbin/nologin rumaq-scraper`.
3. Create the root-only env files from the templates and fill them in:
   `/etc/homepage/proxy.env`, `/etc/gunbatte/proxy.env`,
   `/etc/rumaq-scraper/env`, `/etc/rumaq-scraper/render.env` (0600 root:root).
   The first apply refuses to render a project whose env file is missing or
   loose.
4. Retire the packaged logrotate stanzas by rename (keep `dpkg` from prompting
   on upgrade):
   `sudo mv /etc/logrotate.d/nginx /etc/logrotate.d/nginx.disabled` and the
   same for `postgresql-common`.
5. Run the applier's first apply; then run the doctor and the rollback drill
   from `runbook/BOOTSTRAP.md`.
6. Only then point each project's deploy at `vps-deploy` (the project repos are
   separate changes; this repository cannot edit them).

## Deferred (explicitly not in phase 2)

- **Project deploy scripts** still speak their old paths (gunbatte's
  `rsync`/`systemctl`, RumaQ's `rsync`/`selfcheck`, KajianQ's whole deploy).
  The new sudoers fragments replace the old grants for gunbatte and rumaq, so
  those deploys fail closed until the project's switch to `vps-deploy`. This is
  the cutover, deliberately left to the owner; no live box was touched here.
- **KajianQ** keeps its byte-identical host configuration and grant. It is the
  drift baseline for its own deploy, not switched to `vps-deploy`.
- **certbot** is still the writer of the TLS half of homepage's and gunbatte's
  live site files. The applier installs those templates once; template changes
  use the installed add-only reconcile helper.
- **DNS, packages, service accounts, branch protection** are owner sessions,
  not applier artifacts.

## Not expressible as a file (the owner's sudo)

These are real host actions the manifest format cannot carry. They are listed
here so they are not mistaken for omissions:

| Action | Why a file cannot express it |
| --- | --- |
| create `rumaq-scraper` (`useradd`) | the applier installs files; it does not create accounts |
| create `/etc/*/env` and fill secrets | secrets must never be committed; the applier refuses a missing/loose env file |
| rename packaged logrotate stanzas to `.disabled` | a one-time rename of package-owned files, not a file we own |
| `certbot --nginx` / `certbot certonly` | certbot issues and edits certificates; the repository never holds a key or cert path |
| install Chromium's apt shared libraries | package state, once, after the first RumaQ deploy |
| `systemctl enable --now rumaq-scraper.timer` + `RUMAQ_PUBLISH=true` | the go-live decision spends money; deliberately not a manifest side effect |
| branch protection / deploy keys | GitHub-side state, bootstrapped from `runbook/BOOTSTRAP.md` |

## Changing a once-installed site

The applier never rewrites a `once` artifact. For homepage/gunbatte:

1. Change the template in this repository and merge it.
2. Render it with the real env on the box (or take the rendered output from the
   applier's plan) and review the diff against `/etc/nginx/sites-available/`.
3. For gunbatte, prefer `sudo /usr/local/sbin/gunbatte-nginx-reconcile` for the
   add-only sections; for a wholesale template change, install the rendered file
   and re-run `certbot --nginx` for the affected names.
4. `sudo nginx -t && sudo systemctl reload nginx`, then `doctor.sh`.

The rule is the same as `docs/RESOURCES.md` shared rule 3: never mix the
in-place and cert-only patterns, and never edit another app's site file.
