# rumaq/ — RumaQ scraper host configuration

A headless nightly price scrape and a long-lived Scrape Now agent on the shared
box. No inbound listener, no nginx site: the scraper posts a price snapshot to
the RumaQ Worker. This directory owns the units, the deploy contract, the
deploy identity's grant, the ingest-url repair helper, and the directories.

## Layout

| Path | Installed as | Notes |
| --- | --- | --- |
| `systemd/rumaq-scraper.service` | `/etc/systemd/system/rumaq-scraper.service` | Nightly oneshot; timer-driven |
| `systemd/rumaq-scraper.timer` | `/etc/systemd/system/rumaq-scraper.timer` | 23:00 UTC; **live and enabled** (production scrape) |
| `systemd/rumaq-scraper-selfcheck.service` | `/etc/systemd/system/rumaq-scraper-selfcheck.service` | Post-deploy health check |
| `systemd/rumaq-scraper-agent.service` | `/etc/systemd/system/rumaq-scraper-agent.service` | Idle poller; restarted by vps-deploy |
| `bin/rumaq-scraper-ingest-url` | `/usr/local/sbin/rumaq-scraper-ingest-url` | Root-only repair from `render.env` |
| `deploy.conf` | `/etc/vps/deploy/rumaq.conf` (0600) | Swap code, preserve `browsers/`, run self-check |
| `sudoers/rumaq-scraper-deploy` | `/etc/sudoers.d/rumaq-scraper-deploy` | `vps-deploy rumaq` only |
| `env/*.example` | never installed | Templates for `/etc/rumaq-scraper/{env,render.env}` |

## State and browsers

- `/var/lib/rumaq-scraper` (service user, 0750) holds novelty hashes, the
  embedding cache, the publish outbox and `status.json`. It is outside the
  deployed tree and is never touched by a deploy.
- `/srv/rumaq-scraper` (deploy identity) is the code tree. `browsers/` inside it
  is the Chromium revision that matches the shipped `playwright-core`; it is
  revision-managed, not code, so `vps-deploy` preserves it across the swap.

## Go-live (already on)

The nightly timer is **live production**: `enabled` and `active (waiting)`,
with `RUMAQ_PUBLISH=true` in `/etc/rumaq-scraper/env`. The manifest's `enable`
row converges that state, and `runbook/BOOTSTRAP.md` § 3b/§ 6 records the next
elapse before the first apply and verifies it did not move. There is no
enable/disable step in this repository: changing that state is a deliberate
operator change, and the env file must never be reset from the template.

See `docs/DEPLOY.md` for the full bootstrap.
