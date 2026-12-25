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
| `systemd/rumaq-scraper-{agent,selfcheck}.service`, `systemd/rumaq-v2-scheduled.{service,timer}` | `/etc/systemd/system/rumaq-scraper-{agent,selfcheck}.service` (agent runs under `MemoryHigh=900M`/`MemoryMax=1.2G` and `KillMode=process` — RumaQ-pipeline #76; self-check keeps `MemoryHigh=1536M`/`MemoryMax=2G`); `/etc/systemd/system/rumaq-v2-scheduled.{service,timer}` (weekly Superindo v2 runner, Thu/Fri 04:00 UTC = 11:00 WIB, `RandomizedDelaySec=5min`, `Persistent=true`, #72; lock `v2-scheduled.lock`, `TimeoutStartSec=180min`, `TimeoutStopSec=60s`, `MemoryHigh=512M`/`MemoryMax=768M`, `CPUQuota=100%`, `--confirm-paid --max-spend-usd=3.50 --skip-image-enrichment --service-tier=flex`, DB-gated by `run_mode='scheduled'`, status `/var/lib/rumaq-scraper/v2-scheduled.status`) |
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

`/etc/rumaq/scraper.env` (OpenRouter & `GEMINI_API_KEY` extraction/grounding keys, v1 ingest URL/secret, `RUMAQ_PUBLISH`, optional `RUMAQ_V2_INGEST_*`, optional `RUMAQ_V2_SCHEDULED_*`) is read by the three legacy scraper units and `rumaq-v2-scheduled.service` (note: CLI flags `--max-spend-usd=3.50` and `--skip-image-enrichment` in `rumaq-v2-scheduled.service` take precedence over those two env overrides; `RUMAQ_V2_SCHEDULED_MAX_CALLS` applies directly). (`web-api.env` holds optional OIDC, `https://media.rumaq.ahaqqu.com`, ingest-hash and R2 keys — never `GEMINI_API_KEY`; `site.env` holds `RUMAQ_DOMAIN`, `RUMAQ_TLS_CERT`, `RUMAQ_TLS_KEY`; owner-pasted `backup.env` + `restic.pass` configure `rumaq-backup`, writing `/var/lib/rumaq-ops/backup.status`); `/var/lib/rumaq-scraper` is state (including `v2-scheduled.lock` and `v2-scheduled.status`), `/srv/rumaq-scraper` is code with deploy-owned `browsers/`; three hash-pinned `retire|` rows cover the legacy grant, helper and `render.env`; `rumaq-v1.ahaqqu.com` remains on the Cloudflare Worker.

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [RESOURCES](../docs/RESOURCES.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
