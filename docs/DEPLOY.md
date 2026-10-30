# DEPLOY — one contract for every app

The box has one deploy path. A project builds an artifact, uploads it as its
**own** deploy identity, and runs one root-installed helper. The helper reads a
root-only config and does the swap; the project never gets a raw `systemctl`,
`rsync` or `/etc` grant. Each app has its own login identity and sudoers
fragment, so a repository key can run only its own app's helper. The same
helper exposes four bounded service verbs to that identity, acting only on the
app's own `.service` units. Ingress and host configuration remain PR-only
through this repository and the root applier. This file is the contract;
`docs/RESOURCES.md` is the inventory and `docs/ACCESS.md` is who may run what.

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
by `vps-upload` (2775). Upload as the app's own deploy identity; the helper
checks that the file is owned by the contract's `upload_user` — the identity
named in `docs/ACCESS.md` — and that its mode and compressed size are safe
before opening it.

```sh
# <identity> is homepage-deploy, gunbatte-deploy or rumaq-deploy
rsync -a --partial "$app.tar.gz" <identity>@62.83.35.220:/srv/vps-incoming/"$app".tar.gz
```

Never upload into the target tree. The target is root/config-owned and
`vps-deploy` swaps it; a half-uploaded file in the target is exactly what the
swap exists to prevent.

## 3. `vps-deploy <app>`

```sh
ssh gunbatte-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy gunbatte'
```

The three deploy invocations are `vps-deploy homepage`, `vps-deploy gunbatte`
and `vps-deploy rumaq`; each deploy identity has a grant for its own name only
and no account carries two of them.

What the helper does, in order:

1. **Verify** `/etc/vps/deploy/<app>.conf` is a root-owned regular file (not
   group/other writable) and the artifact is a regular `.tar.gz` at the fixed
   `/srv/vps-incoming/<app>.tar.gz`, owned by `upload_user`, within `max_bytes`,
   with no absolute paths, no `..`, no symlinks/hardlinks/devices and no setuid
   bits. The tar table's unpacked total must fit `max_unpacked_bytes`, and the
   staging filesystem must have that much free space plus headroom, before a
   byte is extracted.
2. **Unpack** into a fresh `mktemp -d` tree created by root inside the
   root-owned staging base (`/srv/vps-staging`, `/srv/gunbatte.vps-staging` or
   `/srv/rumaq-scraper.vps-staging`), on the target's filesystem. Extraction
   passes `--no-same-owner --no-same-permissions`; a pre-existing symlink in the
   staging path cannot redirect it because no path component is reused.
3. **Swap** the current target to `<target>.previous`, carry the `preserve`
   paths from it into the new tree, and rename the new tree into place. No
   release/current symlink; downtime is accepted.
4. **Restart** the units the config lists, then wait for them to be active.
5. **Publish** any `publish=<relative>:<absolute>` mapping (gunbatte's
   `website/` to `/srv/gunbatte/website`).
6. **Health** via `health_url` (with optional `health_host`) or
   `health_unit` — a systemd unit name started directly, without a shell; both
   are retried `health_retries` times. There is no `health_command`: no config
   value is ever evaluated as a shell command, and no artifact path can become
   one. On failure it moves the new tree aside, carries the preserved state
   back into the previous tree, restores it, restarts and re-publishes, then
   exits non-zero.

`sudo -n /usr/local/sbin/vps-deploy <app> --rollback` restores
`<target>.previous` and leaves the undone tree at `<target>.failed`.

### Service verbs — bounded to the app's own units

The same grant also allows four day-to-day service verbs:

```sh
# homepage — the static contract declares no units, so every verb refuses
sudo -n /usr/local/sbin/vps-deploy homepage start
sudo -n /usr/local/sbin/vps-deploy homepage stop
sudo -n /usr/local/sbin/vps-deploy homepage restart
sudo -n /usr/local/sbin/vps-deploy homepage status
# gunbatte — bounded to gunbatte.service
sudo -n /usr/local/sbin/vps-deploy gunbatte start
sudo -n /usr/local/sbin/vps-deploy gunbatte stop
sudo -n /usr/local/sbin/vps-deploy gunbatte restart
sudo -n /usr/local/sbin/vps-deploy gunbatte status
# rumaq — bounded to rumaq-scraper-agent.service; the live rumaq-scraper.timer
# is refused
sudo -n /usr/local/sbin/vps-deploy rumaq start
sudo -n /usr/local/sbin/vps-deploy rumaq stop
sudo -n /usr/local/sbin/vps-deploy rumaq restart
sudo -n /usr/local/sbin/vps-deploy rumaq status
```

Each verb reads the same root-installed `/etc/vps/deploy/<app>.conf` and acts
only on the `.service` units its `units=` line declares. `start` and `restart`
call `systemctl` directly (no shell); for a `kind=service` contract they then
wait through at most ten one-second checks for the unit to become active, while
a `kind=oneshot` contract's start is successful when `systemctl` returns 0
because the unit legitimately ends inactive after it completes. `stop` calls
`systemctl stop`; `status` queries `systemctl is-active` and
`systemctl show -p ActiveState,SubState`, prints
`<unit>: <state> (<substate>)`, and exits 0 when the query succeeded even if the
unit is inactive. A failed `systemctl` call, or a `kind=service` start/restart
that never becomes active, exits non-zero. The verbs are not transactional: if a
multi-unit verb fails at the second unit, the first unit keeps the state the
verb set.

The helper refuses an app whose contract declares no units (homepage is
`kind=static`) and refuses every `.timer`: the live `rumaq-scraper.timer`
cannot be started, stopped, restarted or queried through this helper. No unit
name comes from the caller and no verb runs through a shell. A service verb
never edits a unit, runs `daemon-reload`, reloads nginx or writes `/etc`.

Ingress and host configuration changes are PR-only: a site, unit, timer,
sudoers fragment, env template or deploy contract is changed in `ahaqqu/vps`,
reviewed, and installed by the root applier. The service verbs do not widen
that boundary.

The helper logs every step to stdout and to the journal
(`logger -t vps-deploy`); `journalctl -t vps-deploy` is the deploy log. It
refuses an unknown app, a config that is not root-installed, an artifact the
configured deploy identity does not own, and any path under `/etc`.

### What the helper enforces, and what review enforces

Enforced by `vps-deploy` on every run, independent of the manifest:

- the config is root-installed, regular and not group/other-writable;
- the artifact is exactly `/srv/vps-incoming/<app>.tar.gz`, owned by the
  contract's `upload_user`, within the compressed and unpacked limits, and its
  tar table contains only relative regular files and directories;
- the staging base is root-owned (in production), not a symlink, not
  group/other-writable, on the target's filesystem, and the extracted tree is a
  fresh root-created `mktemp -d`;
- the target, staging, previous and publish paths are outside `/etc`, `/usr`
  and the applier's own state;
- only the contract's declared units are restarted and only its declared
  `health_unit` is started; a URL health check runs no shell;
- a service verb acts only on the contract's `.service` units, refuses a
  `.timer`, refuses an app with no units, and, for a `kind=service` contract,
  waits (bounded) for active after `start`/`restart`;
- a post-swap failure restores the previous tree and its preserved state.

Review-enforced, because a file cannot prove it:

- which destination a manifest row names and which owner/group/mode it
  declares (CODEOWNERS routes the row and `bin/plan` shows the diff);
- which repository key is appended to which identity (`vps/identities` names
  the accounts; `docs/ACCESS.md` names the key paths);
- the ownership of each target tree and whether a legacy writer can still
  reach it (the `dir` row declares it; the applier converges an existing path
  against that row on every pass, and a service identity still owns its own
  state directory);
- the contents of every unit, site file and sudoers fragment.

The helper is the only writer of a deployed tree whose contract declares
`root:root`. `/srv/homepage` is that tree: its legacy `ahaqqu:kajianq-deploy
2775` directory is converged to `root:root 0755` by the applier's `dir` row on
the first apply — `decide_dir_action` compares the declared mode and
owner/group with the existing path, and `install_dirs` runs `chown`/`chmod`
when either differs; it is metadata-converging, not create-only, and the
journal records the previous mode. The mode is applied exactly (the applier
writes a five-digit mode, so GNU chmod cannot keep the legacy setgid bit). From
then on the retired homepage rsync as `kajianq-deploy` fails closed, because it
cannot create, replace or remove entries in the root-owned directory. The first
helper deploy replaces every entry root-owned; until that swap, files already
inside keep their previous owners, so run `vps-deploy homepage` promptly after
the key switch. A tree a service identity owns (gunbatte's state, rumaq's
`browsers/`) is the stated per-identity residual in `docs/ACCESS.md`; the
per-app grants, not a filesystem mode, remain the boundary that closes
`vps-deploy <other-app>`.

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
| Deploy identity | `homepage-deploy` | `gunbatte-deploy` | `rumaq-deploy` |
| Service user | `www-data` | `kajianq-deploy` | `rumaq-scraper` |
| Config in repo | `homepage/deploy.conf` | `gunbatte/deploy.conf` | `rumaq/deploy.conf` |
| Installed config | `/etc/vps/deploy/homepage.conf` | `/etc/vps/deploy/gunbatte.conf` | `/etc/vps/deploy/rumaq.conf` |
| Build | static site tree | `make viewer` + `cargo build --release -p gunbatte-server` | Bun bundle + `playwright-core` |
| Artifact | `/srv/vps-incoming/homepage.tar.gz` | `/srv/vps-incoming/gunbatte.tar.gz` | `/srv/vps-incoming/rumaq.tar.gz` |
| Target | `/srv/homepage` | `/home/kajianq-deploy/gunbatte` | `/srv/rumaq-scraper` |
| Staging | `/srv/vps-staging` | `/srv/gunbatte.vps-staging` | `/srv/rumaq-scraper.vps-staging` |
| Units (deploy restart and service verbs) | — (no units; every service verb refuses) | `gunbatte.service` | `rumaq-scraper-agent.service` (never `rumaq-scraper.timer`) |
| Health | URL + host | `http://127.0.0.1:8321/ladder` | `health_unit=rumaq-scraper-selfcheck.service` |
| Preserved | — | `ladder.db replays` | `browsers` |
| Publish | — | `website:/srv/gunbatte/website` | — |
| Limits (systemd unit) | static; nginx workers | `MemoryMax=1G CPUQuota=150%` | `MemoryMax=1G CPUQuota=100%` |
| Target owner / mode | `root:root` 755 (no deploy identity can write it; the legacy rsync fails closed) | `kajianq-deploy:kajianq-deploy` 755 | `rumaq-scraper:rumaq-scraper` 755 (`browsers/` is `rumaq-deploy`) |
| Compressed / unpacked cap | 64 MiB / 256 MiB | 256 MiB / 1 GiB | 512 MiB / 1 GiB |

`limits` and `state_dir` are not deploy-contract keys: the systemd unit owns a
service's resource limits, and the `preserve` list is the only state the helper
carries across a swap. The old keys were parsed but never used, which is why
they are gone rather than documented as operative.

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
   The four **deploy identities** are created by `bin/bootstrap` from
   `vps/identities`, each with an empty `authorized_keys`. A repository's public
   key is appended at that repository's switch (§ 8a of the runbook), not at
   bootstrap; the mapping is in `docs/ACCESS.md`.
3. Create the root-only env files from the templates and fill them in:
   `/etc/homepage/proxy.env`, `/etc/gunbatte/proxy.env` and
   `/etc/rumaq/scraper.env` (0600 root:root; `/etc/rumaq` is 0750).
   RumaQ's live secrets are in `/etc/rumaq-scraper/env`: **move that file** to
   `/etc/rumaq/scraper.env` as root immediately before the first apply, then
   verify `RUMAQ_INGEST_URL` and `RUMAQ_PUBLISH=true` are still present. The
   move is the cutover; do not copy the template over the live file. Keep a
   bridge symlink at the old path until the new units are verified (the runbook
   records the order and both failure branches); the old units still read that
   path, and a failed pass must not leave them pointing at a missing file.
   **Never overwrite an existing file** — the live file holds the production
   keys and `RUMAQ_PUBLISH`, and the timer is already enabled. The first apply
   refuses to render a project whose env file is missing or loose. It also
   retires the old `render.env` and ingest-url helper on their pinned hashes;
   do not remove those by hand.
4. Retire the packaged logrotate stanzas by rename (keep `dpkg` from prompting
   on upgrade):
   `sudo mv /etc/logrotate.d/nginx /etc/logrotate.d/nginx.disabled` and the
   same for `postgresql-common`.
5. Before the first apply, confirm each `sites-enabled/` entry is the symlink
   the manifest declares. certbot can replace the symlink with a regular file
   (gunbatte's live entry is one, size 6104 bytes). A `link` row refuses to
   replace a regular file, and the first apply would abort. Verify
   `sites-available/<app>.conf` carries the live TLS content, then remove the
   regular `sites-enabled` copy and let the applier create the link. The exact
   check and the live hashes are in `runbook/BOOTSTRAP.md` § 3b.
6. Run the applier's first apply; then run the doctor and the rollback drill
   from `runbook/BOOTSTRAP.md`.
7. Only then point each project's deploy at `vps-deploy` (the project repos are
   separate changes; this repository cannot edit them), one project at a time,
   with its key appended and its old `kajianq-deploy` line removed in the same
   session (`runbook/BOOTSTRAP.md` § 8a).

## `/srv/vps-ops` — the applier install and the phase-3 cutover

`/srv/vps-ops/doctor.sh` is installed by the applier from `ops/doctor.sh`; it is
the canonical copy and no app publishes it. Homepage no longer copies the file:
its deploy ships the site artifact and runs `vps-deploy homepage` only, so the
applier is the sole writer of the path.

The installed posture is still the phase-2 one until the phase-3 change lands:

- `/srv/vps-ops` is `ahaqqu:kajianq-deploy` **2775** (setgid, group-writable);
- `/srv/vps-ops/doctor.sh` is `kajianq-deploy:kajianq-deploy 0755`.

That posture is now transitional: the publish it was kept for is gone, so no
writer but the applier needs it. The directory can stay as it is until the owner
is ready; the phase-3 change is one applier pass that declares
`dir|/srv/vps-ops|root|root|755` and
`artifact|config|doctor.sh|/srv/vps-ops/doctor.sh|root|root|755|shell`. The file
is not executed as root (every deploy runs it as its own identity).

When that change lands:

1. Merge and apply the phase-3 manifest rows. There is no homepage step to wait
   for; homepage's publish was removed by its contract switch.
2. Verify `stat -c '%U:%G %a' /srv/vps-ops /srv/vps-ops/doctor.sh` prints
   `root:root 755` for both.
3. The retired homepage `--bootstrap` path no longer exists in that repository,
   so nothing can recreate the 2775 directory.

Until the phase-3 rows land, keep the current `ops/manifest` rows; changing them
in this PR would make the transitional state and `docs/ACCESS.md` disagree.

## Remaining work and explicit non-goals

- **Project deploy scripts:** homepage, gunbatte and RumaQ now build an
  artifact, upload as their own identity and run `vps-deploy <app>`. Their
  repository keys sit on `homepage-deploy`, `gunbatte-deploy` and
  `rumaq-deploy`; the old shared lines were removed from `kajianq-deploy`.
  KajianQ's whole deploy remains on the legacy path until phase 3. RumaQ's old
  install-path artifacts — the legacy sudoers fragment, the ingest-url helper
  and `render.env` — are retired by hash-pinned rows when the consolidated env
  change applies; the live env file moves to `/etc/rumaq/scraper.env`
  immediately before that pass, so the single file owns `RUMAQ_INGEST_URL` and
  no helper rewrites it.
- **homepage's `/srv/vps-ops` publish** — already removed by homepage's
  contract switch; the remaining phase-3 change is the applier's root-owned
  rows — see the cutover order above.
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
| create the project service account `rumaq-scraper` (`useradd`) | the applier installs files; `bin/bootstrap` creates the deploy identities, but the service account is package/project state |
| append each repository's deploy public key to its identity's `authorized_keys` | the private key never reaches the box; the public half is added by the owner at bootstrap |
| create `/etc/*/*.env` and fill secrets | secrets must never be committed; the applier refuses a missing/loose env file |
| move RumaQ's live env file to `/etc/rumaq/scraper.env` | the move is the cutover, performed by the owner as root immediately before the first apply; the applier never installs or rewrites an env file |
| rename packaged logrotate stanzas to `.disabled` | a one-time rename of package-owned files, not a file we own |
| `certbot --nginx` / `certbot certonly` | certbot issues and edits certificates; the repository never holds a key or cert path |
| install Chromium's apt shared libraries | package state, once, after the first RumaQ deploy |
| keep `rumaq-scraper.timer` enabled and `RUMAQ_PUBLISH` as live | the timer is live production; the applier preserves its enabled state, and the env value must match the live file, never be reset from the template |
| branch protection / deploy keys | GitHub-side state, bootstrapped from `runbook/BOOTSTRAP.md` |
