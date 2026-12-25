# RESOURCES — every resource on the box, and which project owns it

The inventory an incident starts from: the box, applications, every declared
resource with its owner and config path, DNS, shared runtimes and root-only env
files. The owner is the artifact's directory (`kajianq`, `homepage`, `gunbatte`,
`rumaq`, `dokumenq`, `autq`, `autq-staging`) or `host`/`vps`/`ops`; the config
path is the declaring file here, and an owner change updates the manifest in the
same PR. [ACCESS](ACCESS.md) has grants, [DEPLOY](DEPLOY.md) contract,
[APPLIER](APPLIER.md) grammar.

## The box

`v2202609422570524352` — `62.83.35.220`, IPv6 `2a0a:4cc0:60:8f96:34d5:71ff:fe47:b855`.
2 vCPU / 4 GB RAM (3.9 GiB usable; disk is scarce), Debian 12 with nginx, systemd,
certbot and Postgres 17 + pgvector. Admin `ahaqqu`; deploy identities
`homepage-deploy`, `gunbatte-deploy`, `rumaq-deploy`, `kajianq-deploy`,
`dokumenq-deploy`, `autq-deploy`, `autq-staging-deploy`, `rumaq-app-deploy`.
Applier `/usr/local/sbin/vps-apply` + `vps-apply.timer` (`/var/lib/vps/repo`); helper `/usr/local/sbin/vps-deploy` with configs in `/etc/vps/deploy/`.

## Applications

| App | Subdomain(s) | Served from | Backend | Owner | Config path |
| --- | --- | --- | --- | --- | --- |
| [homepage](https://github.com/ahaqqu/homepage) | ahaqqu.com, www | `/srv/homepage` (static) | — | homepage | `homepage/manifest` |
| [kajianq](https://github.com/ahaqqu/KajianQ) | kajianq.ahaqqu.com | `/srv/kajianq/web` (PWA); `/v1/*`, `/docs` proxied to `127.0.0.1:8787` | `kajianq-api.service` (Bun) as `kajianq` · Postgres 17 + pgvector on loopback · cron 03:17 · backup 03:15 | kajianq | `kajianq/manifest` |
| [gunbatte](https://github.com/ahaqqu/gunbatte) | play.gunbatte.ahaqqu.com (game) · gunbatte.ahaqqu.com (site) | `/srv/gunbatte/website` (static) + `gunbatte.service` on `127.0.0.1:8321` | `gunbatte-server serve --port 8321 --bind 127.0.0.1` as `kajianq-deploy` · `MemoryMax=1G CPUQuota=150%` | gunbatte | `gunbatte/manifest` |
| [rumaq](https://github.com/ahaqqu/RumaQ) | rumaq.ahaqqu.com (v2 app + API, proxied TLS vhost) · — (legacy scraper paused) | `/srv/rumaq-app` (v2 tree: `rumaq-web-api.service` on `127.0.0.1:8095` + `rumaq-worker.service`) · `/srv/rumaq-scraper` (Bun + Chromium) | v2: web API + worker as `rumaq-app`, migrate unit as `rumaq-migrate`, nginx site with Cloudflare `realip` 404s `/internal/` · legacy scraper: oneshot as `rumaq-scraper`, timer disabled + stopped (v2 safety pause), agent disabled + stopped · `MemoryHigh=900M` / `MemoryMax=1.2G` | rumaq | `rumaq/manifest` |
| [dokumenq](https://github.com/ahaqqu/DokumenQ) | dokumenq.ahaqqu.com | `/v1/*` proxied to `127.0.0.1:8080` (TLS vhost, streaming) | `dokumenq.service` (Rust binary from `/srv/dokumenq.app`) as `dokumenq` · admin listener loopback-only | dokumenq | `dokumenq/manifest` |
| [autq](https://github.com/ahaqqu/AutQ) | autq.ahaqqu.com | `/` proxied to `127.0.0.1:8090` (TLS vhost; `/internal/` answers 404 here) | `autq.service` (Rust binary from `/srv/autq.app`) as `autq` · SQLite WAL in `/var/lib/autq` · sealed admin on loopback only · nightly backup 03:40 · hourly production probe | autq | `autq/manifest` |
| [autq-staging](https://github.com/ahaqqu/AutQ) | autq-staging.ahaqqu.com | `/` proxied to `127.0.0.1:8091` (TLS vhost; `/internal/` answers 404 here) | `autq-staging.service` (Rust binary from `/srv/autq-staging.app`) as `autq-staging` · SQLite WAL in `/var/lib/autq-staging` · staging-only keys/DB/admin token/Google client/service account (D8) | autq-staging | `autq-staging/manifest` |

Off-box: [tepuq.ahaqqu.com](https://tepuq.pages.dev) is a Cloudflare Pages CNAME; [rumaq-v1.ahaqqu.com](https://rumaq-v1.ahaqqu.com) remains on the Cloudflare Worker for legacy RumaQ v1 whose scrape feeds are paused by this box's `rumaq/manifest` (it does not resume scraping).

## Resources

| Resource | Kind | Address / path | Owner | Config path in this repo | Notes |
| --- | --- | --- | --- | --- | --- |
| homepage nginx server block | nginx site | `/etc/nginx/sites-available/homepage.conf` → `sites-enabled/homepage.conf` | homepage | `homepage/nginx/homepage.conf` | Installed once, HTTP-only; certbot adds TLS in place |
| gunbatte nginx server blocks | nginx site | `/etc/nginx/sites-available/gunbatte.conf` → `sites-enabled/gunbatte.conf` | gunbatte | `gunbatte/nginx/gunbatte.conf` | Installed once; two Host-header blocks; certbot adds TLS |
| kajianq nginx server block | nginx site | `/etc/nginx/sites-available/kajianq.conf` → `sites-enabled/kajianq.conf` | kajianq | `kajianq/nginx/kajianq.conf` | Cert-only pattern: template stays authoritative, may be overwritten |
| rumaq nginx server block | nginx site | `/etc/nginx/sites-available/rumaq-v2.conf` → `sites-enabled/rumaq-v2.conf` | rumaq | `rumaq/nginx/rumaq-v2.conf` | Cert-only pattern (vps #55, #68, RumaQ #767); Cloudflare Full (strict) + `realip`; proxies `/`, `/healthz`, `/readyz`, `/account/`, `/api/v1/`, `/api/admin/` (6m upload); `/internal/` answers 404 here |
| `kajianq-api.service` | systemd service | `127.0.0.1:8787`, Bun as `kajianq` | kajianq | `kajianq/systemd/kajianq-api.service` | The API; the site proxies `/v1/*`, `/docs` |
| `kajianq-cron.service` / `.timer` | systemd oneshot + timer | 03:17 daily | kajianq | `kajianq/systemd/kajianq-cron.timer` | Enabled by the applier at bootstrap |
| `kajianq-backup.service` / `.timer` | systemd oneshot + timer | 03:15 daily | kajianq | `kajianq/systemd/kajianq-backup.timer` | Start marker `/var/lib/kajianq/backup-provenance` |
| `autq-backup.service` / `.timer` | systemd oneshot + timer | 03:40 daily | autq | `autq/systemd/autq-backup.timer` | Encrypted restic of both instances' SQLite to R2; keys never backed up (D19); status record `/var/lib/autq-ops/backup.status` |
| `autq-probe.service` / `.timer` | systemd oneshot + timer | hourly | autq | `autq/systemd/autq-probe.timer` | No-login probe of production (discovery, JWKS, authorize bounce); alert = failed unit + journal |
| `gunbatte.service` | systemd service | `127.0.0.1:8321` as `kajianq-deploy` | gunbatte | `gunbatte/systemd/gunbatte.service` | Sandboxed; state in its working dir; `MemoryMax=1G CPUQuota=150%` |
| `rumaq-scraper.service` | systemd oneshot | no listener; timer-driven | rumaq | `rumaq/systemd/rumaq-scraper.service` | Runs as `rumaq-scraper`; `flock` against the agent; nightly peak ≈ 576 MB < `MemoryHigh=900M` < `MemoryMax=1.2G` < 3.9 GiB box RAM with no swap (issue #25) |
| `rumaq-scraper.timer` | systemd timer | 13:00 UTC (20:00 WIB) | rumaq | `rumaq/systemd/rumaq-scraper.timer` | Paused by manifest: `disable_now` disables + stops it; unit and state remain installed |
| `rumaq-scraper-agent.service` | systemd service | no listener; paused by manifest | rumaq | `rumaq/systemd/rumaq-scraper-agent.service` | `disable_now` disables + stops the poller so queued legacy commands cannot start; when separately reactivated it runs the pipeline child under the nightly's `MemoryHigh=900M` / `MemoryMax=1.2G`; `KillMode=process` spares that detached run across a restart (RumaQ-pipeline #76) |
| `rumaq-scraper-selfcheck.service` | systemd oneshot | no listener | rumaq | `rumaq/systemd/rumaq-scraper-selfcheck.service` | Post-deploy health check as the service user; keeps the looser `MemoryHigh=1536M` / `MemoryMax=2G` so the gate cannot fail below the run it proves |
| `rumaq-v2-scheduled.service` / `.timer` | systemd oneshot + timer | Thu,Fri 04:00 UTC (11:00 WIB) | rumaq | `rumaq/systemd/rumaq-v2-scheduled.timer` | Weekly unattended Superindo v2 runner (#72); runs as `rumaq-scraper` with separate `v2-scheduled.lock`, `TimeoutStartSec=180min`, `MemoryHigh=512M` / `MemoryMax=768M`, `--max-spend-usd=3.50 --skip-image-enrichment --service-tier=flex`; DB-gated by `run_mode='scheduled'`; status record `/var/lib/rumaq-scraper/v2-scheduled.status` |
| `rumaq-web-api.service` | systemd service | `127.0.0.1:8095` as `rumaq-app` | rumaq | `rumaq/systemd/rumaq-web-api.service` | RumaQ v2; enabled and started by the manifest's `enable_now` at the activation pass; requires `rumaq-migrate.service`; the doctor names it; `MemoryHigh=512M` / `MemoryMax=768M` |
| `rumaq-worker.service` | systemd service | no listener; as `rumaq-app` | rumaq | `rumaq/systemd/rumaq-worker.service` | RumaQ v2; enabled and started by the manifest's `enable_now` at the activation pass; requires `rumaq-migrate.service`; the doctor names it; `MemoryHigh=512M` / `MemoryMax=768M` |
| `rumaq-migrate.service` | systemd oneshot | `127.0.0.1:5432` as `rumaq-migrate` | rumaq | `rumaq/systemd/rumaq-migrate.service` | RumaQ v2 schema migration; never enabled (no `[Install]` section, `is-enabled` prints `static`); runs before every start of an app unit as their `Requires=`; `MemoryHigh=256M` / `MemoryMax=512M` |
| `rumaq-app-selfcheck.service` | systemd oneshot | loopback `GET /readyz` as `rumaq-app` | rumaq | `rumaq/systemd/rumaq-app-selfcheck.service` | The v2 deploy's health gate (vps #56): curl fetches the body, `rumaq-app-readyz-check` validates it against `/srv/rumaq-app/migrations`; no `[Install]`, nothing enables it |
| `rumaq-app-readyz-check` | checker script | `/usr/local/sbin/rumaq-app-readyz-check` | rumaq | `rumaq/readyz-check.sh` | `root:root` 755; verifies `/readyz` readiness, `behind: false`, and `artifactHead` against `/srv/rumaq-app/migrations` (allowing `ahead: true` rollbacks) |
| `rumaq-backup.service` / `.timer` | systemd oneshot + timer | 04:05 daily | rumaq | `rumaq/systemd/rumaq-backup.timer` | Encrypted restic of `rumaq` Postgres logical dump to R2 (30-day rolling retention); status record `/var/lib/rumaq-ops/backup.status` |
| `rumaq-backup` / `rumaq-restore` | backup scripts | `/usr/local/sbin/rumaq-{backup,restore}` | rumaq | `rumaq/backup/rumaq-backup.sh` | `root:root` 755; backup verifies archive via `pg_restore --list`; restore hard-refuses live `rumaq` and `web-api.env` URLs/DBs (exit 2) |
| `/var/lib/rumaq-ops` | ops record dir | backup status records | rumaq | `rumaq/manifest` | `root:root` 0755; records 0644; no secrets — the doctor reads the record unprivileged |
| Accounts `rumaq-app`, `rumaq-migrate` | system accounts | no login, no home | rumaq | `runbook/BOOTSTRAP.md` | Created by the owner at the one-time setup (runbook § 10); the three v2 units run as them |
| Port 8095 | loopback socket | `rumaq-web-api.service` | rumaq | `rumaq/systemd/rumaq-web-api.service` | RumaQ v2 listener; the doctor checks it and the `/readyz` answer; nginx is the only way in |
| `/srv/rumaq-app` | deployed tree | the swapped v2 app tree, `.previous`/`.failed` slots beside it | rumaq | `rumaq/deploy-app.conf` | Swapped by `vps-deploy rumaq-app`; the contract chowns the unpacked tree to `rumaq-app` 755; the dir row is `rumaq-app:rumaq-app` 755 and the staging base `/srv/rumaq-app.vps-staging` is `root:root` 700 (vps #56) |
| `/etc/rumaq-app` | config dir | `web-api.env`, `worker.env`, `migrate.env`, `site.env`, `backup.env`, `restic.pass` | rumaq | `runbook/BOOTSTRAP.md` | Root-only 0750; env files and restic key are 0600 |
| `vps-apply.service` / `.timer` | systemd service + timer | root applier every 15 min | vps | `vps/systemd/vps-apply.timer` | Fetches, validates, installs the manifests |
| `vps-deploy` | root helper | `/usr/local/sbin/vps-deploy` | vps | `vps/bin/vps-deploy` | The only privileged deploy path, plus the app's four bounded service verbs; never writes `/etc` |
| `gunbatte-nginx-reconcile` | root helper | `/usr/local/sbin/gunbatte-nginx-reconcile` | gunbatte | `gunbatte/nginx/reconcile-limits.sh` | Add-only reconcile of a certbot-owned site file |
| `/srv/vps-ops` | shared directory | `/srv/vps-ops` | ops | `ops/manifest` | `root:root` 755; installed by the applier; the KajianQ, RumaQ and gunbatte deploy gates read the doctor from it |
| `doctor.sh` | shared sweep | `/srv/vps-ops/doctor.sh` | ops | `ops/doctor.sh` | `root:root` 755; installed by the applier; run by the KajianQ, RumaQ and gunbatte deploy gates |
| Port 80 / 443 | listening socket | nginx (`www-data`) | host | `host/manifest` | Package-managed; sites are the project artifacts |
| Port 8787 | loopback socket | `kajianq-api.service` | kajianq | `kajianq/systemd/kajianq-api.service` | Bound on `127.0.0.1` only |
| Port 8321 | loopback socket | `gunbatte.service` | gunbatte | `gunbatte/systemd/gunbatte.service` | Bound on `127.0.0.1` only |
| Port 5432 | loopback socket | Postgres 17 cluster `main` | kajianq | `kajianq/postgres/99-kajianq.conf` | `listen_addresses = 'localhost'`; no remote access |
| Postgres cluster 17 `main` | database cluster | `/var/lib/postgresql/17/main`; `localhost:5432` | kajianq | `kajianq/postgres/99-kajianq.conf` | KajianQ and RumaQ v2 (`rumaq`) use it; pgvector extension |
| Database `kajianq` / role `kajianq` | database + role | `postgres://kajianq@localhost:5432/kajianq` | kajianq | `kajianq/env/api.env.example` | Password root-only; no shared database |
| Database `rumaq` | database | `localhost:5432/rumaq`; schemas `app` and `private` | rumaq | `rumaq/postgres/bootstrap.sql` | Created once by the owner (runbook § 10); owned by `postgres`, UTF8; only the three roles below may connect |
| Roles `rumaq_migrator`, `rumaq_app`, `rumaq_readonly` | PostgreSQL roles | cluster `main`; migrations, application, reports and the restore drill | rumaq | `rumaq/postgres/bootstrap.sql` | None is superuser; `rumaq_migrator` owns both schemas and is the only role with DDL; `rumaq_app` cannot bypass row security; `rumaq_readonly` cannot read `private`; the owner sets each password with psql's `\password` |
| Extensions `vector` 0.8.0 and `pg_trgm` 1.6 | PostgreSQL extensions | database `rumaq`, schema `app` | rumaq | `rumaq/postgres/bootstrap.sql` | Created once by the superuser (`vector` is not trusted); the CI container gate pins both versions |
| `/srv/kajianq` | deployed tree | PWA build, backup tooling | kajianq | `kajianq/manifest` | `root:root` 755; the helper is its only writer; read-only to the API |
| `/srv/kajianq-src` | checkout | KajianQ provisioning re-render | kajianq | `kajianq/README.md` | Owner-managed; not a deploy target |
| `/srv/homepage` | deployed tree | static site | homepage | `homepage/manifest` | `root:root` 0755; only `vps-deploy` writes it; nginx reads it world-readable; a deploy identity's rsync fails closed |
| `/srv/gunbatte/website` | published tree | static marketing site | gunbatte | `gunbatte/manifest` | World-readable; published from the app tree |
| `/home/kajianq-deploy/gunbatte` | deployed tree + state | binary, viewer, website, `ladder.db`, `replays/` | gunbatte | `gunbatte/deploy.conf` | State paths preserved across a swap |
| `/srv/rumaq-scraper` | deployed tree | Bun bundles + `node_modules` | rumaq | `rumaq/deploy.conf` | Owned by `rumaq-scraper` 0755; the deploy identity can write only `browsers/` |
| `/srv/rumaq-scraper/browsers` | chromium revision | Playwright browser cache | rumaq | `rumaq/deploy.conf` | Revision-locked to the shipped `playwright-core`; preserved |
| `/var/lib/rumaq-scraper` | state dir | novelty hashes, cache, outbox, `status.json` | rumaq | `rumaq/manifest` | `rumaq-scraper:rumaq-scraper` 0750 |
| `/var/lib/kajianq/{nginx-client-body,nginx-proxy}` | nginx spill dirs | request/response bodies over nginx's in-memory buffer | kajianq | `kajianq/manifest` | `www-data:www-data` 0700 under a `root:root` 0755 parent that `bin/bootstrap` creates and that must exist before the first apply validates the site (a `dir` row installs after validation); app scoped instead of the shared `/var/lib/nginx` |
| `/var/lib/vps` | applier state | applied set, transactions, protection decision | vps | `bin/apply` | Root-only; never a project target |
| `/srv/vps-incoming` | upload dir | `/srv/vps-incoming/<app>.tar.gz` | vps | `vps/manifest` | `vps-upload` group may write; the helper accepts only the contract's `upload_user` owner |
| `/srv/vps-staging` | staging base | fresh `mktemp -d` tree per deploy | vps | `vps/manifest` | Root-only 0700; same filesystem as the `/srv` targets |
| `/srv/gunbatte.vps-staging` | staging base | fresh root-owned tree beside `/home/kajianq-deploy/gunbatte` | gunbatte | `gunbatte/manifest` | Root-only 0700; outside every deploy identity's home |
| `/srv/kajianq.vps-staging` | staging base | fresh root-owned tree beside `/srv/kajianq` | kajianq | `kajianq/manifest` | Root-only 0700; same filesystem as the target; declared by the manifest |
| `/srv/dokumenq` | state root | DokumenQ data, manifest DB, snapshots, config | dokumenq | `dokumenq/manifest` | `dokumenq:dokumenq` 0700; the unit's only writable path; a migration rsyncs it with the unit stopped |
| `/srv/dokumenq.app` | deployed tree | the swapped `dokumenq` binary | dokumenq | `dokumenq/manifest` | `root:root` 755; only `vps-deploy` writes it; the state root is outside the swap |
| `/srv/dokumenq.app.vps-staging` | staging base | fresh root-owned tree beside `/srv/dokumenq.app` | dokumenq | `dokumenq/manifest` | Root-only 0700; same filesystem as the target |
| `/srv/autq.app` | deployed tree | the swapped `autq` binary (production) | autq | `autq/manifest` | `root:root` 755; only `vps-deploy` writes it; state lives outside the swap |
| `/srv/autq.app.vps-staging` | staging base | fresh root-owned tree beside `/srv/autq.app` | autq | `autq/manifest` | Root-only 0700; same filesystem as the target |
| `/srv/autq-staging.app` | deployed tree | the swapped `autq` binary (staging instance) | autq | `autq/manifest` | `root:root` 755; deploys land here first; the smoke gates promote the same tree |
| `/srv/autq-staging.app.vps-staging` | staging base | fresh root-owned tree beside `/srv/autq-staging.app` | autq | `autq/manifest` | Root-only 0700; declared by the `autq` project (a hyphenated project name cannot carry dir rows) |
| `/var/lib/autq` | state root | SQLite WAL identity database + session store (production) | autq | `autq/manifest` | `autq:autq` 0700; the unit's only writable path; outside the swap |
| `/var/lib/autq-staging` | state root | SQLite WAL identity database + session store (staging) | autq | `autq/manifest` | `autq-staging:autq-staging` 0700; own uid, disjoint from production by design (D8) |
| `/var/lib/autq-ops` | ops record dir | backup status records | autq | `autq/manifest` | `root:root` 0755; records 0644; no secrets — the doctor reads the record unprivileged |
| `/etc/homepage` | config dir | `proxy.env` | homepage | `homepage/manifest` | Root-only 0750; env file 0600 |
| `/etc/gunbatte` | config dir | `proxy.env` | gunbatte | `gunbatte/manifest` | Root-only 0750; env file 0600 |
| `/etc/dokumenq` | config dir | `dokumenq.env`, `secrets/` | dokumenq | `dokumenq/manifest` | Root-only 0750; secrets subdir 0700 (LoadCredential sources) |
| `/etc/autq` | config dir | `autq.env`, `secrets/` (production) | autq | `autq/manifest` | Root-only 0750; secrets subdir 0700 (signing keys dir, HMAC key, admin token, Google secret) |
| `/etc/autq-staging` | config dir | `autq-staging.env`, `secrets/` (staging) | autq | `autq/manifest` | Root-only 0750; disjoint secrets from production (D8); dirs declared by the `autq` project |
| `/etc/rumaq` | config dir | `scraper.env` | rumaq | `rumaq/manifest` | Root-only 0750; the single env file is 0600 |
| `/etc/kajianq` | config dir | `api.env`, `proxy.env`, `backup.env`, `deploy.env`, `restic.pass` | kajianq | `kajianq/manifest` | Root-only 0700 |
| `/etc/vps` | applier config | `deploy.key`, `known_hosts`, `deploy/` | vps | `runbook/BOOTSTRAP.md` | Root-only; deploy configs are 0600 |
| `/etc/vps/deploy/homepage.conf` | deploy config | static target contract | homepage | `homepage/deploy.conf` | Root-only 0600; installed by the applier |
| `/etc/vps/deploy/gunbatte.conf` | deploy config | service target contract | gunbatte | `gunbatte/deploy.conf` | Root-only 0600; rendered from `/etc/gunbatte/proxy.env` |
| `/etc/vps/deploy/rumaq.conf` | deploy config | static/oneshot-health contract | rumaq | `rumaq/deploy.conf` | Root-only 0600 |
| `/etc/kajianq/proxy.env` | env file | render values for the KajianQ site | kajianq | `kajianq/env/proxy.env.example` | Root-only 0600; template only in git |
| `/etc/kajianq/api.env` | env file | API secrets + DB URL | kajianq | `kajianq/env/api.env.example` | Root-only 0600; template only in git |
| `/etc/kajianq/backup.env` | env file | restic repository + credentials | kajianq | `kajianq/env/backup.env.example` | Root-only 0600; template only in git |
| `/etc/autq/backup.env` | env file | restic repository + R2 S3 credentials | autq | `autq/env/backup.env.example` | Root-only 0600; template only in git; owner-pasted; no AutQ secrets (D19) |
| `/etc/kajianq/deploy.env` | env file | deploy preflight values (deploying machine) | kajianq | `kajianq/env/deploy.env.example` | Root-only 0600; template only in git |
| `/etc/homepage/proxy.env` | env file | homepage domain | homepage | `homepage/env/proxy.env.example` | Root-only 0600; created by the owner at bootstrap |
| `/etc/gunbatte/proxy.env` | env file | gunbatte hosts/port/dirs | gunbatte | `gunbatte/env/proxy.env.example` | Root-only 0600; created by the owner at bootstrap |
| `/etc/rumaq/scraper.env` | env file | scraper keys + ingest URL + publish switch | rumaq | `rumaq/env/scraper.env.example` | Root-only 0600; the single service env; only the owner writes it |
| `/etc/dokumenq/dokumenq.env` | env file | DokumenQ non-secret service config | dokumenq | `dokumenq/env/dokumenq.env.example` | Root-only 0600; created by the owner before the first apply |
| `/etc/autq/autq.env` | env file | AutQ non-secret service config (production) | autq | `autq/env/autq.env.example` | Root-only 0600; secrets are LoadCredential sources, never here |
| `/etc/autq-staging/autq-staging.env` | env file | AutQ non-secret service config (staging) | autq | `autq-staging/env/autq-staging.env.example` | Root-only 0600; staging Google client id, never production's |
| `/etc/sudoers.d/kajianq-deploy` | sudoers grant | `vps-deploy kajianq` deploy and `--rollback` + four verbs for `kajianq-api.service` + the post-swap cron start + two read-only diagnostics | kajianq | `kajianq/sudoers/kajianq-deploy` | No raw `systemctl` restart; the helper owns the swap and the restart |
| `/etc/sudoers.d/homepage-deploy` | sudoers grant | `vps-deploy homepage` deploy/rollback + four service verbs (all refuse) + diagnostics | homepage | `homepage/sudoers/homepage-deploy` | The site tree only; no unit, so every service verb refuses |
| `/etc/sudoers.d/gunbatte-deploy` | sudoers grant | `vps-deploy gunbatte` deploy/rollback + four bounded service verbs + diagnostics | gunbatte | `gunbatte/sudoers/gunbatte-deploy` | No raw systemctl/rsync; no timer |
| `/etc/sudoers.d/dokumenq-deploy` | sudoers grant | `vps-deploy dokumenq` deploy/rollback + four bounded verbs for `dokumenq.service` + diagnostics | dokumenq | `dokumenq/sudoers/dokumenq-deploy` | No raw systemctl/rsync; no timer; the operator env/secrets are unreadable to the identity |
| `/etc/sudoers.d/autq-deploy` | sudoers grant | `vps-deploy autq` deploy/rollback + four bounded verbs for `autq.service` + diagnostics | autq | `autq/sudoers/autq-deploy` | No raw systemctl/rsync; no timer; never touches the staging instance |
| `/etc/sudoers.d/autq-staging-deploy` | sudoers grant | `vps-deploy autq-staging` deploy/rollback + four bounded verbs for `autq-staging.service` + diagnostics | autq | `autq-staging/sudoers/autq-staging-deploy` | The first hop of every AutQ release; the smoke gates own promotion |
| `/etc/sudoers.d/rumaq-deploy` | sudoers grant | `vps-deploy rumaq` deploy/rollback + four bounded service verbs + diagnostics | rumaq | `rumaq/sudoers/rumaq-deploy` | No raw systemctl/rsync; the live timer is refused |
| `/home/homepage-deploy/.ssh/authorized_keys` | deploy key | homepage repository key | homepage | `vps/identities` | Created by `bin/bootstrap`; 0600, owned by the identity |
| `/home/gunbatte-deploy/.ssh/authorized_keys` | deploy key | gunbatte repository key | gunbatte | `vps/identities` | Created by `bin/bootstrap`; 0600, owned by the identity |
| `/home/rumaq-deploy/.ssh/authorized_keys` | deploy key | RumaQ repository key | rumaq | `vps/identities` | Created by `bin/bootstrap`; 0600, owned by the identity |
| `/home/kajianq-deploy/.ssh/authorized_keys` | deploy key | KajianQ repository key + the running gunbatte service | kajianq | `vps/identities` | KajianQ's key and gunbatte's service account; the `vps-deploy kajianq` grant |
| `/etc/logrotate.d/vps-nginx-logs` | logrotate stanza | nginx access/error + gunbatte/homepage vhosts | host | `host/logrotate/vps-nginx-logs` | Shared by homepage and gunbatte; one owner per log file; 14-day window |
| `/etc/logrotate.d/kajianq-proxy` | logrotate stanza | `kajianq.access.log`, `kajianq.error.log` | kajianq | `kajianq/logrotate/kajianq-proxy` | Personal-data retention: 14 days |
| `/etc/logrotate.d/kajianq-postgres` | logrotate stanza | `/var/log/postgresql/*.log` | kajianq | `kajianq/logrotate/kajianq-postgres` | `su postgres postgres` |
| `/etc/systemd/journald.conf.d/kajianq.conf` | journald drop-in | retention cap for the KajianQ journal | kajianq | `kajianq/journald/kajianq.conf` | |
| TLS lineage `ahaqqu.com` (+www) | certificate | `/etc/letsencrypt/live/...` | homepage | `homepage/nginx/homepage.conf` | In-place certbot; one lineage |
| TLS lineage `kajianq.ahaqqu.com` | certificate | `/etc/letsencrypt/live/...` | kajianq | `kajianq/nginx/kajianq.conf` | Cert-only certbot; template authoritative |
| TLS lineage `play.gunbatte.ahaqqu.com` + `gunbatte.ahaqqu.com` | certificate | `/etc/letsencrypt/live/...` | gunbatte | `gunbatte/nginx/gunbatte.conf` | In-place certbot; one lineage, two names |
| certbot renewal timer | systemd timer | package-managed | host | `host/manifest` | Not declared; package owns it |
| Packaged logrotate stanzas | logrotate | `nginx.disabled`, `postgresql-common.disabled` | host | `host/manifest` | Renamed `.disabled` at bootstrap; the package owns upgrades |

## Shared Bun, Chromium, Postgres

Bun is pinned at `/usr/bin/bun` 1.4.0: deploys build with the version they run
(`/usr/bin/bun --version`), and the applier never upgrades it. Chromium:
`playwright-core` ships its revision, and the RumaQ deploy installs it into `/srv/rumaq-scraper/browsers`
(deploy-owned, `PLAYWRIGHT_BROWSERS_PATH`), which `vps-deploy` preserves; Playwright's shared
libraries and pdftoppm (`poppler-utils`, RumaQ's Indomaret render at 150 DPI) are one-time root
apt actions — a missing binary fails the store red with a typed error, never a silent zero.
Postgres is 17 + pgvector on `localhost:5432`, loopback only: KajianQ's `kajianq`
database and role, and RumaQ v2's `rumaq` database with three roles of its own
(rows above; created once by the owner, runbook § 10). The applier installs
`kajianq/postgres/99-kajianq.conf`, restarting Postgres when it changes. Gunbatte is SQLite.

## Root-only env files

| File | Read by | Holds |
| --- | --- | --- |
| `/etc/kajianq/proxy.env` | applier render (`kajianq` site) | domain, TLS cert/key paths, API upstream |
| `/etc/kajianq/api.env` | `kajianq-api.service`, `kajianq-cron.service` | provider keys, database URL, admin credential |
| `/etc/kajianq/backup.env` | `kajianq-backup.service` | restic repository and password file, database URL |
| `/etc/autq/backup.env` | `autq-backup.service` | restic repository, R2 S3 credentials, restic password file path (never AutQ secrets) |
| `/etc/dokumenq/dokumenq.env` | `dokumenq.service` | listener addresses, caps, rate limits (§7.3; secrets are LoadCredential files, never here) |
| `/etc/autq/autq.env` | `autq.service` | listener, public URL (the OIDC issuer), SQLite URL, Google client id (secrets are LoadCredential files, never here) |
| `/etc/autq-staging/autq-staging.env` | `autq-staging.service` | same shape as production; staging issuer and staging-only Google client id |
| `/etc/homepage/proxy.env` | applier render (`homepage` site, deploy config) | homepage domain |
| `/etc/gunbatte/proxy.env` | applier render (unit, site, deploy config) | game/site hostnames, port, app and web-root paths |
| `/etc/rumaq/scraper.env` | four `rumaq` scraper/v2-scheduled units | OpenRouter & Gemini keys, ingest URL and secret, `RUMAQ_PUBLISH`, optional `RUMAQ_V2_INGEST_*`, optional `RUMAQ_V2_SCHEDULED_*` |
| `/etc/rumaq-app/web-api.env` | `rumaq-web-api.service` | application database URL (role `rumaq_app`), listener port, log level |
| `/etc/rumaq-app/worker.env` | `rumaq-worker.service` | log level; no secret and no database URL |
| `/etc/rumaq-app/migrate.env` | `rumaq-migrate.service` | the migrator database URL (role `rumaq_migrator`); read by this unit alone |
| `/etc/rumaq-app/site.env` | applier render (`rumaq-v2.conf`) | `RUMAQ_DOMAIN` (`rumaq.ahaqqu.com`), `RUMAQ_TLS_CERT`, `RUMAQ_TLS_KEY` (vps #55, #767) |
| `/etc/rumaq-app/backup.env` | `rumaq-backup.service`, `rumaq-restore` | restic repository, R2 S3 credentials, `/etc/rumaq-app/restic.pass` path, scratch `RESTORE_TARGET_URL` (owner-pasted; never RumaQ app secrets) |
| `/etc/vps/deploy.key` | applier git fetch | read-only GitHub deploy key |
| `/etc/vps/deploy/*.conf` | `vps-deploy` | per-app deploy contracts, 0600 root |

The applier never installs or rewrites an env file: it checks ownership and mode
only; `env/*.example` ships `CHANGE_ME`, the owner fills the real files at bootstrap ([BOOTSTRAP](../runbook/BOOTSTRAP.md)).

## DNS

The zone is hand-managed in the Cloudflare dashboard — no IaC owns it. This table is what must exist; `ops/doctor.sh` resolves every row, and **Owner** is who answers for the record, not who runs Cloudflare.

| Name | Type | Target | Proxy | Serves | Owner |
| --- | --- | --- | --- | --- | --- |
| `ahaqqu.com` | A + AAAA | `62.83.35.220` · `2a0a:4cc0:60:8f96:34d5:71ff:fe47:b855` | proxied | homepage | homepage |
| `www.ahaqqu.com` | CNAME | `ahaqqu.com` | proxied | homepage | homepage |
| `kajianq.ahaqqu.com` | A | `62.83.35.220` | **DNS-only** | kajianq | kajianq |
| `gunbatte.ahaqqu.com` | A | `62.83.35.220` | **DNS-only** | gunbatte site | gunbatte |
| `play.gunbatte.ahaqqu.com` | A | `62.83.35.220` | **DNS-only** | gunbatte game (WebSocket) | gunbatte |
| `dokumenq.ahaqqu.com` | A | `62.83.35.220` | **DNS-only** | DokumenQ file service | dokumenq |
| `autq.ahaqqu.com` | A | `62.83.35.220` | **DNS-only** | AutQ identity provider (production) | autq |
| `autq-staging.ahaqqu.com` | A | `62.83.35.220` | **DNS-only** | AutQ identity provider (staging) | autq-staging |
| `rumaq.ahaqqu.com` | A | `62.83.35.220` | proxied | RumaQ v2 app + API (VPS, Full strict + `realip`, #767) | rumaq |
| `rumaq-v1.ahaqqu.com` | Worker custom domain | created by the Worker deploy | proxied | Legacy RumaQ v1 app + API on Cloudflare Worker | rumaq |
| `tepuq.ahaqqu.com` | CNAME | `tepuq.pages.dev` | proxied | Cloudflare Pages | host |

The grey-cloud rows are load-bearing: the Cloudflare proxy hides the player's
address from nginx (blinding gunbatte's ceilings) and jitters the 10 Hz game.
`doctor.sh` resolves every row (`DOCTOR_DNS_DIRECT` / `DOCTOR_DNS_RESOLVED` are
its lists): direct names answer with this box's IPv4, the rest must resolve,
NXDOMAIN fails the gate; a record change updates this table in the same PR.

## Shared rules

1. **nginx picks apps by Host header.** One `<app>.conf` per app in
   `sites-available/`, symlinked into `sites-enabled/`; never edit another app's
   file or rely on file order.
2. **`sites-enabled/` is include-globbed wholesale.** A stray backup or editor
   temp there becomes a duplicate listener and takes down `nginx -t` box-wide;
   keep backups elsewhere and let `doctor.sh` flag strays.
3. **certbot owns the TLS half of every live site file**, one pattern per app:
   *in-place* (`certbot --nginx`, homepage and gunbatte) — install the template
   HTTP-only, once, and reconcile later changes add-only
   (`gunbatte-nginx-reconcile`); *cert-only* (`certbot certonly`, kajianq) —
   certbot edits no server block, so the template stays authoritative. Never mix
   the patterns or edit another app's file.
4. **TLS is one lineage per issuance**, renewed by the certbot timer:
   `ahaqqu.com` (+www), `kajianq.ahaqqu.com`, and
   `play.gunbatte.ahaqqu.com` + `gunbatte.ahaqqu.com` (one lineage, two names);
   `sudo certbot certificates` lists them.
5. **No app trusts another app.** No shared state, credentials or database; if
   two apps must talk, that is an HTTP API over loopback with its own auth.
6. **One owner per log file.** logrotate skips a file claimed by two stanzas and
   the unit exits non-zero. Debian's packaged `nginx` and `postgresql-common`
   stanzas are renamed `.disabled` at bootstrap; `vps-nginx-logs` covers every
   other nginx log, and `kajianq-postgres` claims `/var/log/postgresql/*.log`.
7. **One owner per host artifact.** Every file under `/etc` or `/usr/local/sbin`
   is declared in exactly one `*/manifest` at the verified commit. Deploy
   identities run only their own `vps-deploy <app>` and bounded verbs; the helper
   never writes `/etc`; ingress and host configuration are PR-only.
8. **`once` files have one writer after the first install.** Homepage's and
   gunbatte's nginx sites belong to certbot after the HTTP-only install; the
   applier records them and never rewrites or removes them.
9. **State is preserved across a swap.** `vps-deploy` carries the `preserve`
   paths (gunbatte's `ladder.db`/`replays`, rumaq's `browsers`) into the new tree
   and restores them on rollback; a deploy never silently deletes state.

## Runbooks

- **The shared gate** — `doctor.sh` (`ops/doctor.sh` → `/srv/vps-ops/doctor.sh`),
  run by each doctor-bearing app's post-deploy gate; world-readable, so **never
  put a secret in it.** If `nginx -t` fails box-wide, move anything that is not
  an app symlink out of `/etc/nginx/sites-enabled/` (e.g. to `/root/`), then re-run it.
- **A deploy went bad** — `sudo /usr/local/sbin/vps-deploy <app> --rollback`
  restores the previous tree and restarts the app; the undone tree is `<target>.failed`.
- **Adding an app** — add DNS, a project directory with `manifest` +
  `deploy.conf` + `env/*.example`, the nginx site, its sudoers fragment, a row
  here and in [DEPLOY](DEPLOY.md), then let the applier install it. Bootstrap:
  [BOOTSTRAP](../runbook/BOOTSTRAP.md).
