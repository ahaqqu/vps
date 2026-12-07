# DEPLOY — one contract for every app

Every app builds an artifact, uploads it as its own deploy identity, and runs one
root-installed helper. The helper reads a root-only config and swaps the tree;
the project never gets a raw `systemctl`, `rsync` or `/etc` grant — KajianQ's
cron start is the one exception. Host configuration stays PR-only through this
repository and the root applier ([APPLIER](APPLIER.md), [ACCESS](ACCESS.md)).

```
build → upload artifact → vps-deploy <app> → health / rollback
```

## Build and upload

Build a self-contained tree and tar its **contents** at the root (no leading
directory): `tar -czf "$app.tar.gz" -C "$stage" .`

The artifact is code only; state and revision-pinned caches live outside it or
are named in the contract's `preserve` list (gunbatte `ladder.db replays`, rumaq
`browsers`). Build with the box's pinned Bun and Chromium
([RESOURCES § Shared](RESOURCES.md#shared-bun-chromium-postgres)). DokumenQ's
artifact is a single self-contained Rust binary — the tarball contains just the
`dokumenq` executable (`tar -czf dokumenq.tar.gz -C target/release dokumenq`),
its state lives outside the swap entirely, and the contract declares no
`preserve`. AutQ ships the same single-Rust-binary shape (`autq.tar.gz` /
`autq-staging.tar.gz`), built inside `rust:1-bookworm` so the binary links
against the box's Debian 12 glibc, with state outside the swap and no
`preserve`. Upload only to
`/srv/vps-incoming/<app>.tar.gz` (group `vps-upload`, 2775) as the app's own
identity, never into the target tree: the helper swaps the whole tree, and a
half-uploaded file in it is what the swap exists to prevent.

```sh
rsync -a --partial "$app.tar.gz" <identity>@62.83.35.220:/srv/vps-incoming/"$app".tar.gz
```

## `vps-deploy <app>`

```sh
ssh gunbatte-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy gunbatte'
```

What the helper does, in order:

1. **Verify** `/etc/vps/deploy/<app>.conf` is a root-owned regular file (not
   group/other-writable) and the artifact is a regular `.tar.gz` at the fixed
   path, owned by `upload_user`, within `max_bytes`, with no absolute paths,
   `..`, non-regular files, symlinks/hardlinks/devices or setuid bits. The tar table's unpacked
   total must fit `max_unpacked_bytes` plus staging headroom.
2. **Unpack** into a fresh root-created `mktemp -d` inside the root-owned staging
   base (`/srv/vps-staging`, `/srv/kajianq.vps-staging`,
   `/srv/gunbatte.vps-staging`, `/srv/rumaq-scraper.vps-staging`,
   `/srv/rumaq-app.vps-staging`,
   `/srv/dokumenq.app.vps-staging`, `/srv/autq.app.vps-staging`,
   `/srv/autq-staging.app.vps-staging`), with
   `--no-same-owner --no-same-permissions`.
3. **Swap** the target to `<target>.previous`, carry the `preserve` paths across
   (state keeps its owner: `target_owner` covers the artifact, never `preserve`),
   and rename the new tree into place (no release/current symlink; downtime accepted).
4. **Restart** the units the contract lists, then wait for them to be active,
   and **publish** any `publish=<relative>:<absolute>` mapping (gunbatte's
   `website/` to `/srv/gunbatte/website`).
5. **Health** via `health_url` (+ optional `health_host`) or `health_unit`,
   retried `health_retries` times. A `health_unit` starts directly, without a
   shell; there is no `health_command`. RumaQ's self-check is a oneshot:
   `systemctl start` returning 0 is the proof the nightly job would run. On
   failure the helper restores the previous tree and its preserved state, then
   exits non-zero.

`sudo -n /usr/local/sbin/vps-deploy <app> --rollback` restores
`<target>.previous`, leaves `<target>.failed`, and logs to `journalctl -t vps-deploy`.

## Service verbs

```sh
# homepage — kind=static declares no units, so every verb refuses
sudo -n /usr/local/sbin/vps-deploy homepage start
sudo -n /usr/local/sbin/vps-deploy homepage stop
sudo -n /usr/local/sbin/vps-deploy homepage restart
sudo -n /usr/local/sbin/vps-deploy homepage status
# gunbatte — bounded to gunbatte.service
sudo -n /usr/local/sbin/vps-deploy gunbatte start
sudo -n /usr/local/sbin/vps-deploy gunbatte stop
sudo -n /usr/local/sbin/vps-deploy gunbatte restart
sudo -n /usr/local/sbin/vps-deploy gunbatte status
# rumaq — kind=static with units= during the v2 safety pause, so every verb refuses (rumaq-scraper-agent.service and rumaq-scraper.timer stay paused)
sudo -n /usr/local/sbin/vps-deploy rumaq start
sudo -n /usr/local/sbin/vps-deploy rumaq stop
sudo -n /usr/local/sbin/vps-deploy rumaq restart
sudo -n /usr/local/sbin/vps-deploy rumaq status
# rumaq-app — bounded to rumaq-web-api.service + rumaq-worker.service (the activation's enable_now rows enable and start both units)
sudo -n /usr/local/sbin/vps-deploy rumaq-app start
sudo -n /usr/local/sbin/vps-deploy rumaq-app stop
sudo -n /usr/local/sbin/vps-deploy rumaq-app restart
sudo -n /usr/local/sbin/vps-deploy rumaq-app status
# dokumenq — bounded to dokumenq.service; the helper proves the loopback healthz
sudo -n /usr/local/sbin/vps-deploy dokumenq start
sudo -n /usr/local/sbin/vps-deploy dokumenq stop
sudo -n /usr/local/sbin/vps-deploy dokumenq restart
sudo -n /usr/local/sbin/vps-deploy dokumenq status
# autq — bounded to autq.service; staging deploys (autq-staging) gate the promote
sudo -n /usr/local/sbin/vps-deploy autq start
sudo -n /usr/local/sbin/vps-deploy autq stop
sudo -n /usr/local/sbin/vps-deploy autq restart
sudo -n /usr/local/sbin/vps-deploy autq status
# autq-staging — the first hop of every AutQ release; its own identity and unit
sudo -n /usr/local/sbin/vps-deploy autq-staging start
sudo -n /usr/local/sbin/vps-deploy autq-staging stop
sudo -n /usr/local/sbin/vps-deploy autq-staging restart
sudo -n /usr/local/sbin/vps-deploy autq-staging status
```

Each verb reads `/etc/vps/deploy/<app>.conf` and acts only on the `.service`
units its `units=` line declares. `start`/`restart` call `systemctl` directly;
on a `kind=service` contract they wait up to ten one-second checks for active,
while a `kind=oneshot` contract succeeds on exit 0 (its unit ends inactive by
design). `stop` calls `systemctl stop`; `status` prints the state from
`is-active` and `show -p ActiveState,SubState` and exits 0 when the query
succeeded. The verbs are not transactional.

The helper refuses an app whose contract declares no units (homepage is
`kind=static`, and `rumaq` keeps `kind=static` with `units=` during the v2
safety pause) and refuses every `.timer`: the paused `rumaq-scraper.timer` cannot
be started, stopped, restarted or queried. No unit name comes from the caller and
no verb runs through a shell; a verb never edits a unit, runs `daemon-reload`,
reloads nginx or writes `/etc`. Ingress and host configuration changes are
PR-only; the verbs do not widen that boundary. While `rumaq/manifest` declares the
v2 safety pause, `rumaq-scraper-agent.service` stays out of `units=` so deploys
keep it stopped, and the applier's `disable_now` rows keep both paused;
reactivation requires a reviewed manifest and deploy-contract change plus the
applicable program gate.

## Per-app values

| | homepage | gunbatte | rumaq | kajianq | dokumenq | autq | autq-staging | rumaq-app |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Repository | [ahaqqu/homepage](https://github.com/ahaqqu/homepage) | [ahaqqu/gunbatte](https://github.com/ahaqqu/gunbatte) | [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ) | [ahaqqu/KajianQ](https://github.com/ahaqqu/KajianQ) | [ahaqqu/DokumenQ](https://github.com/ahaqqu/DokumenQ) | [ahaqqu/AutQ](https://github.com/ahaqqu/AutQ) | [ahaqqu/AutQ](https://github.com/ahaqqu/AutQ) | [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ) |
| Kind | static | service | static (oneshot health) | service | service | service | service | service |
| Deploy identity | `homepage-deploy` | `gunbatte-deploy` | `rumaq-deploy` | `kajianq-deploy` | `dokumenq-deploy` | `autq-deploy` | `autq-staging-deploy` | `rumaq-app-deploy` |
| Service user | `www-data` | `kajianq-deploy` | `rumaq-scraper` | `kajianq` | `dokumenq` | `autq` | `autq-staging` | `rumaq-app` |
| Config | `homepage/deploy.conf` → `/etc/vps/deploy/homepage.conf` | `gunbatte/deploy.conf` → `/etc/vps/deploy/gunbatte.conf` | `rumaq/deploy.conf` → `/etc/vps/deploy/rumaq.conf` | `kajianq/deploy.conf` → `/etc/vps/deploy/kajianq.conf` | `dokumenq/deploy.conf` → `/etc/vps/deploy/dokumenq.conf` | `autq/deploy.conf` → `/etc/vps/deploy/autq.conf` | `autq-staging/deploy.conf` → `/etc/vps/deploy/autq-staging.conf` | `rumaq/deploy-app.conf` → `/etc/vps/deploy/rumaq-app.conf` |
| Artifact | `/srv/vps-incoming/homepage.tar.gz` | `/srv/vps-incoming/gunbatte.tar.gz` | `/srv/vps-incoming/rumaq.tar.gz` | `/srv/vps-incoming/kajianq.tar.gz` | `/srv/vps-incoming/dokumenq.tar.gz` | `/srv/vps-incoming/autq.tar.gz` | `/srv/vps-incoming/autq-staging.tar.gz` | `/srv/vps-incoming/rumaq-app.tar.gz` |
| Target | `/srv/homepage` | `/home/kajianq-deploy/gunbatte` | `/srv/rumaq-scraper` | `/srv/kajianq` | `/srv/dokumenq.app` | `/srv/autq.app` | `/srv/autq-staging.app` | `/srv/rumaq-app` |
| Units (restart + verbs) | — (no units; every verb refuses) | `gunbatte.service` | — (no units during v2 pause; every verb refuses; `rumaq-scraper-agent.service` and `rumaq-scraper.timer` stay paused) | `kajianq-api.service` | `dokumenq.service` | `autq.service` | `autq-staging.service` | `rumaq-web-api.service` + `rumaq-worker.service` (never `rumaq-migrate.service` — dependency-only) |
| Health | URL + `Host` header | `http://127.0.0.1:8321/ladder` | `health_unit=rumaq-scraper-selfcheck.service` | `https://kajianq.ahaqqu.com/v1/health`, 30 retries | `http://127.0.0.1:8080/v1/healthz`, 20 retries | `http://127.0.0.1:8090/healthz`, 20 retries | `http://127.0.0.1:8091/healthz`, 20 retries | `health_unit=rumaq-app-selfcheck.service` (loopback `/readyz`, byte-compared), 3 retries |
| Preserved | — | `ladder.db replays` | `browsers` | — | — (state lives in `/srv/dokumenq`, outside the swap) | — (state lives in `/var/lib/autq`, outside the swap) | — (state lives in `/var/lib/autq-staging`, outside the swap) | — (state lives in PostgreSQL, outside the swap) |
| Target owner / mode | `root:root` 755 (only `vps-deploy` writes it) | `kajianq-deploy:kajianq-deploy` 755 | `rumaq-scraper:rumaq-scraper` 755 (`browsers/` is `rumaq-deploy`) | `root:root` 755 (only `vps-deploy` writes it) | `root:root` 755 (only `vps-deploy` writes it) | `root:root` 755 (only `vps-deploy` writes it) | `root:root` 755 (only `vps-deploy` writes it) | `rumaq-app:rumaq-app` 755 |
| Compressed / unpacked cap | 64 MiB / 256 MiB | 256 MiB / 1 GiB | 512 MiB / 1 GiB | 512 MiB / 1 GiB | 64 MiB / 256 MiB | 64 MiB / 256 MiB | 64 MiB / 256 MiB | 512 MiB / 1 GiB |

Resource limits live in the systemd unit, not the contract; `preserve` is the
only state carried across a swap. The config is installed by the app's manifest
(mode 0600) and validated by the applier's `deploy` validator.

## Enforced vs review-enforced

Enforced by `vps-deploy` on every run: the config is root-installed, regular and
not group/other-writable; the artifact is exactly
`/srv/vps-incoming/<app>.tar.gz`, owned by `upload_user`, within the caps;
staging is root-owned, private and on the target's filesystem; target, staging,
previous and publish are outside `/etc`, `/usr` and applier state; only declared
units restart and only the declared `health_unit` starts; a service verb is
bounded to the contract's `.service` units, refuses a `.timer` and an app with
no units, and waits (bounded) for active; a post-swap failure restores the previous tree.

Review-enforced, because a file cannot prove it: which destination a manifest row
names and its owner/group/mode (`CODEOWNERS` routes it, `bin/plan` shows the
diff); which key is appended to which identity (`vps/identities`, key paths in
[ACCESS](ACCESS.md)); each target tree's ownership and who can reach it (the
`dir` row declares it); and the contents of every unit, site file and sudoers
fragment.

## `/srv/vps-ops`

`ops/manifest` declares `dir|/srv/vps-ops|root|root|755` and
`artifact|config|doctor.sh|/srv/vps-ops/doctor.sh|root|root|755|shell`: the
applier is the only writer; the KajianQ, RumaQ, gunbatte and dokumenq deploy
identities run the world-readable file unprivileged. Verify with
`stat -c '%U:%G %a' /srv/vps-ops /srv/vps-ops/doctor.sh` (`root:root 755`).

## Current boundaries

`/srv/homepage` is `root:root 0755`, so only `vps-deploy` writes it; a tree a
service identity owns (gunbatte's state, rumaq's `browsers/`) is the residual in
[ACCESS](ACCESS.md). Certbot edits homepage's and gunbatte's live site files —
see [RESOURCES § Shared rules](RESOURCES.md#shared-rules).
