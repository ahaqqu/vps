# rumaq — RumaQ scraper host configuration

A nightly price scrape and a long-lived Scrape Now agent, no inbound listener.
Code: [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ); this directory owns
[`manifest`](manifest) ([grammar](../docs/APPLIER.md)), units, timer, deploy
contract, grant and `env/scraper.env.example`.

| Path | Installed as |
| --- | --- |
| `systemd/rumaq-scraper.service` + `.timer` | `/etc/systemd/system/rumaq-scraper.service` + `.timer` (nightly, 23:00 UTC) |
| `systemd/rumaq-scraper-{agent,selfcheck}.service` | `/etc/systemd/system/rumaq-scraper-{agent,selfcheck}.service` |
| `deploy.conf`, `sudoers/rumaq-deploy` | `/etc/vps/deploy/rumaq.conf` (0600), `/etc/sudoers.d/rumaq-deploy` |

## Deploy

The [deploy workflow](https://github.com/ahaqqu/RumaQ/blob/main/.github/workflows/deploy.yml)
builds the Bun bundle and uploads `/srv/vps-incoming/rumaq.tar.gz` as
`rumaq-deploy`, then runs:

    ssh rumaq-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy rumaq'

It swaps `/srv/rumaq-scraper`, keeps `browsers/`, restarts the agent and proves
the deploy by starting the self-check. The four bounded verbs act on the agent;
`rumaq-scraper.timer` is live production and every verb refuses it
([DEPLOY](../docs/DEPLOY.md), [ACCESS](../docs/ACCESS.md)).

## Env, state and retirements

`/etc/rumaq/scraper.env` holds the Gemini key, ingest URL/secret and
`RUMAQ_PUBLISH` (live `true`); the units read it, and the runbook bridges the
old path until the new units are verified. `/var/lib/rumaq-scraper` is state;
`/srv/rumaq-scraper` is code and only `browsers/` is deploy-owned; three
hash-pinned `retire|` rows cover the legacy grant, helper and `render.env`.

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [RESOURCES](../docs/RESOURCES.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
