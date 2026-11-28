# rumaq — RumaQ scraper host configuration

Paused legacy nightly scrape and Scrape Now agent, no inbound listener; units, code, state, and data remain for v1 (RumaQ #761).
Code: [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ); this directory owns
[`manifest`](manifest) ([grammar](../docs/APPLIER.md)), units, timer, deploy
contract, grant and `env/scraper.env.example`; `postgres/bootstrap.sql` is RumaQ v2's one-time database bootstrap, run from the runbook and never installed. The Indomaret render shells out
to `pdftoppm` (`poppler-utils`, a one-time root apt action like Playwright's
shared libraries — [RESOURCES § Shared](../docs/RESOURCES.md#shared-bun-chromium-postgres));
a missing binary fails the store red, never a silent zero.

| Path | Installed as |
| --- | --- |
| `systemd/rumaq-scraper.service` + `.timer` | `/etc/systemd/system/rumaq-scraper.service` + `.timer` (nightly, 13:00 UTC = 20:00 WIB; app fetch deadline 90 min + 30 min post-deadline headroom = 120 min < `TimeoutStartSec=150min` < 24 h interval; `TimeoutStopSec=60s`; `MemoryHigh=900M` throttles at ≈1.7× the ~576 MB nightly peak and `MemoryMax=1.2G` is the OOM backstop, issue #25) |
| `systemd/rumaq-scraper-{agent,selfcheck}.service` | `/etc/systemd/system/rumaq-scraper-{agent,selfcheck}.service` (the agent runs the scrape child under the nightly's `MemoryHigh=900M`/`MemoryMax=1.2G` pair; the self-check keeps the looser `MemoryHigh=1536M`/`MemoryMax=2G` so the gate cannot fail below the run it proves; the agent's `KillMode=process` spares the detached, self-reporting run across a restart — RumaQ-pipeline #76 — while both oneshots keep systemd's default, since their whole tree must die with them) |
| `systemd/rumaq-{web-api,worker,migrate}.service`, `env/{web-api,worker,migrate}.env.example` | `/etc/systemd/system/rumaq-{web-api,worker,migrate}.service` (RumaQ v2, #763: installed, disabled and stopped until the activation; the migrate unit runs only as the app units' dependency; its env files live in `/etc/rumaq-app`) |
| `deploy.conf`, `sudoers/rumaq-deploy` | `/etc/vps/deploy/rumaq.conf` (0600), `/etc/sudoers.d/rumaq-deploy` |

## Deploy

The [deploy workflow](https://github.com/ahaqqu/RumaQ/blob/main/.github/workflows/deploy.yml)
builds the Bun bundle and uploads `/srv/vps-incoming/rumaq.tar.gz` as
`rumaq-deploy`, then runs:

    ssh rumaq-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy rumaq'

It swaps `/srv/rumaq-scraper` (keeping `browsers/`), restarts the agent and proves
the deploy via the self-check. The four bounded verbs act on the agent; the
`rumaq-scraper.timer` refuses them all ([DEPLOY](../docs/DEPLOY.md), [ACCESS](../docs/ACCESS.md)).

## Env, state and retirements

`/etc/rumaq/scraper.env` (OpenRouter key, ingest URL/secret, `RUMAQ_PUBLISH` live `true`) is read by the
three units; `/var/lib/rumaq-scraper` is state, `/srv/rumaq-scraper` is code with deploy-owned
`browsers/`; three hash-pinned `retire|` rows cover the legacy grant, helper and `render.env`.

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [RESOURCES](../docs/RESOURCES.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
