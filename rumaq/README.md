# rumaq — RumaQ scraper host configuration

Paused legacy nightly scrape and Scrape Now agent, no inbound listener; units, code, state, and data remain for v1 (RumaQ #761).
Code: [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ); this directory owns
[`manifest`](manifest) ([grammar](../docs/APPLIER.md)), units, timer, deploy
contracts, grants and `env/scraper.env.example`; `postgres/bootstrap.sql` is RumaQ
v2's one-time database bootstrap, run from the runbook and never installed. The
Indomaret render shells out to `pdftoppm` (`poppler-utils`, a one-time root apt
action like Playwright's shared libraries — [RESOURCES § Shared](../docs/RESOURCES.md#shared-bun-chromium-postgres)); a missing binary fails the store red, never a silent zero.

| Path | Installed as |
| --- | --- |
| `systemd/rumaq-scraper.service` + `.timer` | `/etc/systemd/system/rumaq-scraper.service` + `.timer` (nightly, 13:00 UTC = 20:00 WIB; app fetch deadline 90 min + 30 min post-deadline headroom = 120 min < `TimeoutStartSec=150min` < 24 h interval; `TimeoutStopSec=60s`; `MemoryHigh=900M` throttles at ≈1.7× the ~576 MB nightly peak and `MemoryMax=1.2G` is the OOM backstop, issue #25) |
| `systemd/rumaq-scraper-{agent,selfcheck}.service` | `/etc/systemd/system/rumaq-scraper-{agent,selfcheck}.service` (the agent runs the scrape child under the nightly's `MemoryHigh=900M`/`MemoryMax=1.2G` pair; the self-check keeps the looser `MemoryHigh=1536M`/`MemoryMax=2G` so the gate cannot fail below the run it proves; the agent's `KillMode=process` spares the detached, self-reporting run across a restart — RumaQ-pipeline #76 — while both oneshots keep systemd's default, since their whole tree must die with them) |
| `systemd/rumaq-{web-api,worker,migrate,app-selfcheck}.service`, `env/{web-api,worker,migrate,site}.env.example`, `nginx/rumaq-v2.conf` | `/etc/systemd/system/rumaq-{web-api,worker,migrate,app-selfcheck}.service`, `/etc/nginx/sites-available/rumaq-v2.conf` (RumaQ v2 at `rumaq.ahaqqu.com`, #763 + #56 + #68 + #767: `enable_now` starts app units, migrate runs as dependency, self-check is deploy gate; Cloudflare `realip` + Full strict; nginx proxies `/`, `/api/v1/`, `/api/admin/` [6m upload], `/account/`, `/healthz`, `/readyz` and 404s `/internal/`) |
| `deploy.conf`, `sudoers/rumaq-deploy`; `deploy-app.conf`, `sudoers/rumaq-app-deploy`, `readyz-check.sh`; `systemd/rumaq-backup.{service,timer}`, `backup/rumaq-{backup,restore}.sh`, `env/backup.env.example` | `/etc/vps/deploy/rumaq.conf` + `/etc/sudoers.d/rumaq-deploy` (the scraper); `/etc/vps/deploy/rumaq-app.conf` + `/etc/sudoers.d/rumaq-app-deploy`, `/usr/local/sbin/rumaq-app-readyz-check` (v2, #56); `/usr/local/sbin/rumaq-{backup,restore}` (nightly 04:05 restic dump, 30-day retention, live-DB-refusing restore, #57) |

## Deploy

The [deploy workflow](https://github.com/ahaqqu/RumaQ/blob/main/.github/workflows/deploy.yml)
builds the Bun bundle and uploads `/srv/vps-incoming/rumaq.tar.gz` as
`rumaq-deploy`, then runs:

    ssh rumaq-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy rumaq'

It swaps `/srv/rumaq-scraper` (keeping `browsers/`) and proves the deploy via the
self-check without starting `rumaq-scraper-agent.service` (`kind=static`, `units=`,
so all four service verbs and the timer refuse; [DEPLOY](../docs/DEPLOY.md), [ACCESS](../docs/ACCESS.md)).

RumaQ v2 deploys through its own contract (#56): `rumaq-app-deploy` uploads `/srv/vps-incoming/rumaq-app.tar.gz` and runs `sudo -n /usr/local/sbin/vps-deploy rumaq-app`; the helper swaps `/srv/rumaq-app`, each app unit's `Requires=` runs `rumaq-migrate.service` first, the two app units restart, and `rumaq-app-selfcheck.service` proves the swap via `/readyz` (supporting `ahead=false` and `ahead=true` rollbacks); `--rollback` restores `.previous`.

## Env, state and retirements

`/etc/rumaq/scraper.env` (OpenRouter & `GEMINI_API_KEY` extraction/grounding keys, v1 ingest URL/secret, `RUMAQ_PUBLISH`, optional `RUMAQ_V2_INGEST_*`) is read by the three units (`web-api.env` holds optional OIDC, `https://media.rumaq.ahaqqu.com`, ingest-hash and R2 keys — never `GEMINI_API_KEY`; `site.env` holds `RUMAQ_DOMAIN`, `RUMAQ_TLS_CERT`, `RUMAQ_TLS_KEY`; owner-pasted `backup.env` + `restic.pass` configure `rumaq-backup`, writing `/var/lib/rumaq-ops/backup.status`); `/var/lib/rumaq-scraper` is state, `/srv/rumaq-scraper` is code with deploy-owned `browsers/`; three hash-pinned `retire|` rows cover the legacy grant, helper and `render.env`; `rumaq-v1.ahaqqu.com` remains on the Cloudflare Worker.

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [RESOURCES](../docs/RESOURCES.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
