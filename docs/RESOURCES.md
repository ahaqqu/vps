# RESOURCES — every resource on the box, and which project owns it

The inventory the incident runbook starts from. It folds in the old
`homepage/provision/vps/MACHINE.md` (the same facts, now with an explicit
**Owner** and a config path in this repository for every row) and keeps its
shared rules. When a row's owner changes, both the manifest and this table
change in the same pull request.

The owner is the project directory that carries the artifact — `kajianq`,
`homepage`, `gunbatte`, `rumaq` — or `host`/`vps`/`ops` for box-level things.
The config path is the file in this repository that declares or explains it.
A resource with no config path is host/package managed; that is stated, not
guessed.

## The box

| | |
| --- | --- |
| Host | `v2202609422570524352` — Netcup-style naming |
| IPv4 | `62.83.35.220` |
| IPv6 | `2a0a:4cc0:60:8f96:34d5:71ff:fe47:b855` |
| Size | 2 vCPU / 4 GB RAM (disk is the scarce resource — see gunbatte's replays) |
| OS | Debian 12, nginx, systemd, certbot, Postgres 17 + pgvector |
| Admin login | `ahaqqu` (human; the only identity that bootstraps) |
| Deploy identities | one per app — `homepage-deploy`, `gunbatte-deploy`, `rumaq-deploy`; `kajianq-deploy` is frozen for phase 3 (see `docs/ACCESS.md`) |
| Applier | `/usr/local/sbin/vps-apply` + `vps-apply.timer`, checkout at `/var/lib/vps/repo` |
| Deploy helper | `/usr/local/sbin/vps-deploy`, configs in `/etc/vps/deploy/` |

## Applications

| App | Subdomain(s) | Served from | Backend | Owner | Config path |
| --- | --- | --- | --- | --- | --- |
| homepage | ahaqqu.com, www | `/srv/homepage` (static) | — | homepage | `homepage/manifest` |
| kajianq | kajianq.ahaqqu.com | `/srv/kajianq/web` (PWA); `/v1/*`, `/docs` proxied to `127.0.0.1:8787` | `kajianq-api.service` (bun) as `kajianq` · Postgres 17 + pgvector on loopback · `kajianq-cron.timer` 03:17 · `kajianq-backup.timer` 03:15 | kajianq | `kajianq/manifest` |
| gunbatte | play.gunbatte.ahaqqu.com (game) · gunbatte.ahaqqu.com (site) | `/srv/gunbatte/website` (static) + `gunbatte.service` on `127.0.0.1:8321` | `gunbatte-server serve --port 8321 --bind 127.0.0.1` as `kajianq-deploy` · `MemoryMax=1G`, `CPUQuota=150%`, ProtectSystem=strict | gunbatte | `gunbatte/manifest` |
| rumaq-scraper | — (timer only, no inbound) | `/srv/rumaq-scraper` (bun bundle + chromium) | `rumaq-scraper.service` (oneshot) as `rumaq-scraper` · timer 23:00 UTC · self-check gate · posts to the RumaQ Worker | rumaq | `rumaq/manifest` |

Off-box (no resources here): [tepuq.ahaqqu.com](https://tepuq.pages.dev) is a
Cloudflare Pages project attached by CNAME; [rumaq.ahaqqu.com](https://rumaq.ahaqqu.com)
is a Cloudflare Worker custom domain serving app + API on one origin; its
nightly price data comes from this box's `rumaq-scraper.timer`, but the app
itself consumes no box resources.

## Resources

| Resource | Kind | Address / path | Owner | Config path in this repo | Notes |
| --- | --- | --- | --- | --- | --- |
| homepage nginx server block | nginx site | `/etc/nginx/sites-available/homepage.conf` → `sites-enabled/homepage.conf` | homepage | `homepage/nginx/homepage.conf` | Installed once, HTTP-only; certbot adds TLS in place |
| gunbatte nginx server blocks | nginx site | `/etc/nginx/sites-available/gunbatte.conf` → `sites-enabled/gunbatte.conf` | gunbatte | `gunbatte/nginx/gunbatte.conf` | Installed once; two Host-header blocks; certbot adds TLS |
| kajianq nginx server block | nginx site | `/etc/nginx/sites-available/kajianq.conf` → `sites-enabled/kajianq.conf` | kajianq | `kajianq/nginx/kajianq.conf` | Cert-only pattern: template stays authoritative, may be overwritten |
| `kajianq-api.service` | systemd service | `127.0.0.1:8787`, Bun as `kajianq` | kajianq | `kajianq/systemd/kajianq-api.service` | Unit is the API; site proxies `/v1/*`, `/docs` |
| `kajianq-cron.service` / `.timer` | systemd oneshot + timer | 03:17 daily | kajianq | `kajianq/systemd/kajianq-cron.timer` | Timer enabled by the applier at bootstrap |
| `kajianq-backup.service` / `.timer` | systemd oneshot + timer | 03:15 daily | kajianq | `kajianq/systemd/kajianq-backup.timer` | Start marker `/srv/kajianq/backup-pending` |
| `gunbatte.service` | systemd service | `127.0.0.1:8321` as `kajianq-deploy` | gunbatte | `gunbatte/systemd/gunbatte.service` | Sandboxed; state in its working dir |
| `rumaq-scraper.service` | systemd oneshot | no listener; timer-driven | rumaq | `rumaq/systemd/rumaq-scraper.service` | Runs as `rumaq-scraper`; `flock` against the agent |
| `rumaq-scraper.timer` | systemd timer | 23:00 UTC (06:00 WIB) | rumaq | `rumaq/systemd/rumaq-scraper.timer` | Live production: enabled + active; the manifest converges that state and the runbook verifies it |
| `rumaq-scraper-agent.service` | systemd service | no listener; polls every 15s | rumaq | `rumaq/systemd/rumaq-scraper-agent.service` | Idle until a command is queued; restarted by `vps-deploy` and controllable through its bounded service verbs |
| `rumaq-scraper-selfcheck.service` | systemd oneshot | no listener | rumaq | `rumaq/systemd/rumaq-scraper-selfcheck.service` | Post-deploy health check (runs as the service user) |
| `vps-apply.service` / `.timer` | systemd service + timer | root applier every 15 min | vps | `vps/systemd/vps-apply.timer` | Fetches, validates, installs the manifests |
| `vps-deploy` | root helper | `/usr/local/sbin/vps-deploy` | vps | `vps/bin/vps-deploy` | The only privileged deploy path, plus the app's four bounded service verbs for its own `.service` units; never writes `/etc` |
| `gunbatte-nginx-reconcile` | root helper | `/usr/local/sbin/gunbatte-nginx-reconcile` | gunbatte | `gunbatte/nginx/reconcile-limits.sh` | Add-only reconcile of a certbot-owned site file |
| `doctor.sh` | shared sweep | `/srv/vps-ops/doctor.sh` | ops | `ops/doctor.sh` | Installed by the applier; run by every deploy gate |
| Port 80 / 443 | listening socket | nginx (`www-data`) | host | `host/manifest` | Package-managed; sites are the project artifacts |
| Port 8787 | loopback socket | `kajianq-api.service` | kajianq | `kajianq/systemd/kajianq-api.service` | Bound on `127.0.0.1` only |
| Port 8321 | loopback socket | `gunbatte.service` | gunbatte | `gunbatte/systemd/gunbatte.service` | Bound on `127.0.0.1` only |
| Port 5432 | loopback socket | Postgres 17 cluster `main` | kajianq | `kajianq/postgres/99-kajianq.conf` | `listen_addresses = 'localhost'`; no remote access |
| Postgres cluster 17 `main` | database cluster | `/var/lib/postgresql/17/main`; `localhost:5432` | kajianq | `kajianq/postgres/99-kajianq.conf` | Only KajianQ uses Postgres; pgvector extension |
| Database `kajianq` / role `kajianq` | database + role | `postgres://kajianq@localhost:5432/kajianq` | kajianq | `kajianq/env/api.env.example` | Password root-only; no shared database |
| `/srv/kajianq` | deployed tree | PWA build, backup tooling | kajianq | `kajianq/manifest` | Owned by `kajianq-deploy`; read-only to the API |
| `/srv/kajianq-src` | checkout | re-render KajianQ provisioning | kajianq | `kajianq/README.md` | Retired at the phase-3 switchover |
| `/srv/homepage` | deployed tree | static site | homepage | `homepage/manifest` | `root:root` 0755; `vps-deploy` is the only writer (its first swap makes every entry root-owned), nginx reads it world-readable, and the retired legacy rsync as `kajianq-deploy` fails closed |
| `/srv/gunbatte/website` | published tree | static marketing site | gunbatte | `gunbatte/manifest` | World-readable; published from the app tree |
| `/home/kajianq-deploy/gunbatte` | deployed tree + state | binary, viewer, website, `ladder.db`, `replays/` | gunbatte | `gunbatte/deploy.conf` | State paths preserved across a swap |
| `/srv/rumaq-scraper` | deployed tree | Bun bundles + `node_modules` | rumaq | `rumaq/deploy.conf` | Owned by `rumaq-scraper` 0755; the deploy identity can write only `browsers/` |
| `/srv/rumaq-scraper/browsers` | chromium revision | Playwright browser cache | rumaq | `rumaq/deploy.conf` | Revision-locked to the shipped `playwright-core`; preserved |
| `/var/lib/rumaq-scraper` | state dir | novelty hashes, cache, outbox, `status.json` | rumaq | `rumaq/manifest` | `rumaq-scraper:rumaq-scraper` 0750 |
| `/var/lib/vps` | applier state | applied set, transactions, protection decision | vps | `bin/apply` | Root-only; never a project target |
| `/srv/vps-incoming` | upload dir | `/srv/vps-incoming/<app>.tar.gz` | vps | `vps/manifest` | `vps-upload` group (all deploy identities) may write; the helper accepts only the contract's `upload_user` owner |
| `/srv/vps-staging` | staging base | fresh `mktemp -d` tree per deploy | vps | `vps/manifest` | Root-only 0700, not group/other-writable; same filesystem as the `/srv` targets |
| `/srv/gunbatte.vps-staging` | staging base | fresh root-owned tree beside `/home/kajianq-deploy/gunbatte` | gunbatte | `gunbatte/manifest` | Root-only 0700; replaces the old staging inside the deploy identity's home |
| `/etc/homepage` | config dir | `proxy.env` | homepage | `homepage/manifest` | Root-only 0750; env file 0600 |
| `/etc/gunbatte` | config dir | `proxy.env` | gunbatte | `gunbatte/manifest` | Root-only 0750; env file 0600 |
| `/etc/rumaq` | config dir | `scraper.env` | rumaq | `rumaq/manifest` | Root-only 0750; the single env file is 0600 |
| `/etc/kajianq` | config dir | `api.env`, `proxy.env`, `backup.env`, `deploy.env`, `restic.pass` | kajianq | `kajianq/manifest` | Root-only 0700; never committed |
| `/etc/vps` | applier config | `deploy.key`, `known_hosts`, `deploy/` | vps | `runbook/BOOTSTRAP.md` | Root-only; deploy configs are 0600 |
| `/etc/vps/deploy/homepage.conf` | deploy config | static target contract | homepage | `homepage/deploy.conf` | Root-only 0600; installed by the applier |
| `/etc/vps/deploy/gunbatte.conf` | deploy config | service target contract | gunbatte | `gunbatte/deploy.conf` | Root-only 0600; rendered from `/etc/gunbatte/proxy.env` |
| `/etc/vps/deploy/rumaq.conf` | deploy config | service/oneshot contract | rumaq | `rumaq/deploy.conf` | Root-only 0600 |
| `/etc/kajianq/proxy.env` | env file | render values for the KajianQ site | kajianq | `kajianq/env/proxy.env.example` | Root-only 0600; template only in git |
| `/etc/kajianq/api.env` | env file | API secrets + DB URL | kajianq | `kajianq/env/api.env.example` | Root-only 0600; template only in git |
| `/etc/kajianq/backup.env` | env file | restic repository + credentials | kajianq | `kajianq/env/backup.env.example` | Root-only 0600; template only in git |
| `/etc/kajianq/deploy.env` | env file | deploy preflight values | kajianq | `kajianq/env/deploy.env.example` | Root-only 0600; template only in git |
| `/etc/homepage/proxy.env` | env file | homepage domain | homepage | `homepage/env/proxy.env.example` | Root-only 0600; created by the owner at bootstrap |
| `/etc/gunbatte/proxy.env` | env file | gunbatte hosts/port/dirs | gunbatte | `gunbatte/env/proxy.env.example` | Root-only 0600; created by the owner at bootstrap |
| `/etc/rumaq/scraper.env` | env file | scraper keys + ingest URL + publish switch | rumaq | `rumaq/env/scraper.env.example` | Root-only 0600; the single service env. The owner moves the live file here at cutover; the applier never installs or rewrites it |
| `/etc/sudoers.d/kajianq-deploy` | sudoers grant | KajianQ's legacy grant | kajianq | `kajianq/sudoers/kajianq-deploy` | Byte-identical in phase 2; not switched |
| `/etc/sudoers.d/homepage-deploy` | sudoers grant | `vps-deploy homepage` deploy/rollback + four service verbs (all refuse) + diagnostics | homepage | `homepage/sudoers/homepage-deploy` | The site tree only; no unit, so every service verb refuses |
| `/etc/sudoers.d/gunbatte-deploy` | sudoers grant | `vps-deploy gunbatte` deploy/rollback + four bounded service verbs + diagnostics | gunbatte | `gunbatte/sudoers/gunbatte-deploy` | No raw systemctl/rsync; no timer |
| `/etc/sudoers.d/rumaq-deploy` | sudoers grant | `vps-deploy rumaq` deploy/rollback + four bounded service verbs + diagnostics | rumaq | `rumaq/sudoers/rumaq-deploy` | No raw systemctl/rsync; the live timer is refused |
| `/home/homepage-deploy/.ssh/authorized_keys` | deploy key | homepage repository key | homepage | `vps/identities` | Created by `bin/bootstrap`; 0600, owned by the identity |
| `/home/gunbatte-deploy/.ssh/authorized_keys` | deploy key | gunbatte repository key | gunbatte | `vps/identities` | Created by `bin/bootstrap`; 0600, owned by the identity |
| `/home/rumaq-deploy/.ssh/authorized_keys` | deploy key | RumaQ repository key | rumaq | `vps/identities` | Created by `bin/bootstrap`; 0600, owned by the identity |
| `/home/kajianq-deploy/.ssh/authorized_keys` | deploy key | KajianQ repository key + the running gunbatte service | kajianq | `vps/identities` | Frozen phase-2 account; no `vps-deploy` grant |
| `/etc/logrotate.d/vps-nginx-logs` | logrotate stanza | nginx access/error + gunbatte/homepage vhosts | host | `host/logrotate/vps-nginx-logs` | Shared by homepage and gunbatte; one owner per log file; 14-day window |
| `/etc/logrotate.d/kajianq-proxy` | logrotate stanza | `kajianq.access.log`, `kajianq.error.log` | kajianq | `kajianq/logrotate/kajianq-proxy` | Personal-data retention: 14 days |
| `/etc/logrotate.d/kajianq-postgres` | logrotate stanza | `/var/log/postgresql/*.log` | kajianq | `kajianq/logrotate/kajianq-postgres` | `su postgres postgres` |
| `/etc/systemd/journald.conf.d/kajianq.conf` | journald drop-in | retention cap for the KajianQ journal | kajianq | `kajianq/journald/kajianq.conf` | |
| TLS lineage `ahaqqu.com` (+www) | certificate | `/etc/letsencrypt/live/...` | homepage | `homepage/nginx/homepage.conf` | In-place certbot; one lineage |
| TLS lineage `kajianq.ahaqqu.com` | certificate | `/etc/letsencrypt/live/...` | kajianq | `kajianq/nginx/kajianq.conf` | Cert-only certbot; template authoritative |
| TLS lineage `play.gunbatte.ahaqqu.com` + `gunbatte.ahaqqu.com` | certificate | `/etc/letsencrypt/live/...` | gunbatte | `gunbatte/nginx/gunbatte.conf` | In-place certbot; one lineage, two names |
| certbot renewal timer | systemd timer | package-managed | host | `host/manifest` | Not declared; package owns it |
| Packaged logrotate stanzas | logrotate | `nginx.disabled`, `postgresql-common.disabled` | host | `host/manifest` | Retired by rename at bootstrap; see `docs/DEPLOY.md` |

RumaQ's old config directory and its two files are not resources after the
cutover. The owner moves the live secrets file to `/etc/rumaq/scraper.env`
before the first apply; the same pass retires the old
`/usr/local/sbin/rumaq-scraper-ingest-url` helper and
`/etc/rumaq-scraper/render.env` on their pinned hashes. Nothing installs or
rewrites the new env file — only the owner does.

## DNS (the `ahaqqu.com` zone)

The zone is **hand-managed in the Cloudflare dashboard** — no IaC owns it.
This table is the inventory of what must exist, and `ops/doctor.sh` resolves
every row on every app deploy. The **Owner** column is who answers for the
record, not who runs Cloudflare.

| Name | Type | Target | Proxy | Serves | Owner |
| --- | --- | --- | --- | --- | --- |
| `ahaqqu.com` | A + AAAA | `62.83.35.220` · `2a0a:4cc0:60:8f96:34d5:71ff:fe47:b855` | proxied | homepage | homepage |
| `www.ahaqqu.com` | CNAME | `ahaqqu.com` | proxied | homepage | homepage |
| `kajianq.ahaqqu.com` | A | `62.83.35.220` | **DNS-only** | kajianq | kajianq |
| `gunbatte.ahaqqu.com` | A | `62.83.35.220` | **DNS-only** | gunbatte site | gunbatte |
| `play.gunbatte.ahaqqu.com` | A | `62.83.35.220` | **DNS-only** | gunbatte game (WebSocket) | gunbatte |
| `rumaq.ahaqqu.com` | Worker custom domain | created by the Worker deploy | proxied | RumaQ app + API | rumaq |
| `tepuq.ahaqqu.com` | CNAME | `tepuq.pages.dev` | proxied | Cloudflare Pages | host |

**The grey-cloud rows are load-bearing.** Behind the Cloudflare proxy nginx
sees a Cloudflare address instead of the player's, which blinds the per-IP
ceilings in gunbatte's site file — and a 10 Hz game pays the proxy hop in
jitter. DNS-only, not proxied.

`doctor.sh` resolves every row on every app deploy: names served by this box
must resolve to this box's IPv4, proxied/off-box names must resolve, and
NXDOMAIN fails the shared gate (a migration moves a name, it never deletes a
live one). Adding, moving or deleting a record updates this table in the same
pull request; the doctor's `DOCTOR_DNS_DIRECT` / `DOCTOR_DNS_RESOLVED` defaults
are the executable copy of the two name lists.

## Shared rules (the ones incidents taught us)

1. **nginx picks apps by Host header.** One `<app>.conf` per app in
   `sites-available/`, symlinked into `sites-enabled/`. Never edit another
   app's file; never rely on file order.
2. **`sites-enabled/` is include-globbed wholesale.** Every file there is
   parsed as config — a stray backup, editor temp, or `.bak` becomes a
   duplicate of every listener and takes down `nginx -t` for the whole box
   (seen live: the gunbatte limits reconcile of 2026-10-01). Backups and
   scratch files belong anywhere else; `doctor.sh` flags strays.
3. **certbot owns the TLS half of every live site file — via one of two
   patterns, and each app follows one consistently:**
   - *In-place* (`certbot --nginx`): homepage and gunbatte. certbot edits the
     live file, so the template is installed HTTP-only, **once**, and later
     template changes reconcile *add-only* (`gunbatte-nginx-reconcile`).
   - *Cert-only* (`certbot certonly`): kajianq. certbot edits no server
     block; the template stays authoritative and may be overwritten
     wholesale by the applier.
   Neither pattern may be mixed within an app, and neither may edit another
   app's file.
4. **TLS is one lineage per issuance**, auto-renewed by the certbot timer:
   `ahaqqu.com` (+www), `kajianq.ahaqqu.com` (the retired
   `62.83.35.220.sslip.io` lineage was deleted at the 2026-09-29 hostname
   switch), and `play.gunbatte.ahaqqu.com` + `gunbatte.ahaqqu.com` (one
   lineage, two names). `certbot certificates` lists them (needs root).
5. **No app trusts another app.** No shared state, no shared credentials, no
   app reaching into another's files. If two apps ever need to talk, that is
   a deliberate HTTP API over loopback with its own auth — not a shared
   database.
6. **One owner per log file.** logrotate refuses a file claimed by two
   stanzas ("duplicate log entry" → the file is skipped and the unit exits
   non-zero, which is how `logrotate.service` sat failed for days —
   ahaqqu/KajianQ#330). The box retires Debian's packaged `nginx` and
   `postgresql-common` stanzas to `*.disabled` and owns the leftovers itself:
   `vps-nginx-logs` (host-owned) covers every nginx log except the two kajianq
   ones, which `kajianq-proxy` claims; `kajianq-postgres` claims
   `/var/log/postgresql/*.log`.
7. **One owner per host artifact.** Every file under `/etc` or
   `/usr/local/sbin` that this box needs is declared in exactly one
   `*/manifest` at the verified commit. Each app's deploy identity runs only
   its own `vps-deploy <app>` (deploy, rollback and the four bounded service
   verbs), and the helper never writes `/etc`. Ingress and host configuration
   stay PR-only through this repository and the root applier. The helper is the
   only *privileged* writer of an app tree; a service identity still owns its
   own state directory. Deployed trees themselves are root-owned or
   service-user-owned as their contract declares — `/srv/homepage` is
   `root:root 0755`, so no deploy identity owns it and the retired legacy
   rsync fails closed. `docs/ACCESS.md` states the residual risk per identity.
8. **`once` files have one writer after the first install.** homepage's and
   gunbatte's nginx sites belong to certbot after the HTTP-only first install;
   the applier records them, never rewrites them, and never removes them.
9. **State is preserved across a swap.** `vps-deploy` carries the paths named
   in a config's `preserve` list (gunbatte's `ladder.db`/`replays`, rumaq's
   `browsers`) into the new tree before the rename, and restores them on a
   rollback. A deploy never silently deletes state.

## Runbooks

- **`doctor.sh` (the shared gate)** — canonical in `ops/doctor.sh`, installed
  by the applier at `/srv/vps-ops/doctor.sh`. Homepage no longer publishes a
  copy; the current file is `kajianq-deploy:kajianq-deploy 0755` inside the
  2775 directory as a transitional phase-2 posture, and the phase-3 change
  flips both to `root:root 0755` (the documented cutover in `docs/DEPLOY.md`).
  Every app's post-deploy gate runs that one file; there are no vendored
  duplicates. The file is world-readable, so the standing rule: **never put a
  secret in `doctor.sh`.**
- **`nginx -t` suddenly fails box-wide** → a stray file in `sites-enabled/` is
  the first suspect: `ls -la /etc/nginx/sites-enabled/` (anything that is not
  an app symlink moves out, e.g. to `/root/`), then `nginx -t` again.
- **A deploy went bad** → `sudo /usr/local/sbin/vps-deploy <app> --rollback`
  restores the previous tree and restarts the app; the undone tree is at
  `<target>.failed` for inspection.
- **Adding a new app** → add DNS, a project directory with `manifest` +
  `deploy.conf` + `env/*.example`, the nginx site (once-render), its sudoers
  fragment, a row here and in `docs/DEPLOY.md`, then let the applier install
  it. The project's deploy builds the artifact and calls
  `vps-deploy <app>`.
