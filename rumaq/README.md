# rumaq/ — RumaQ scraper host configuration

A headless nightly price scrape and a long-lived Scrape Now agent on the shared
box. No inbound listener, no nginx site: the scraper posts a price snapshot to
the RumaQ Worker. This directory owns the units, the deploy contract, the
deploy identity's grant, the ingest-url repair helper, and the directories.

## Layout

| Path | Installed as | Notes |
| --- | --- | --- |
| `systemd/rumaq-scraper.service` | `/etc/systemd/system/rumaq-scraper.service` | Nightly oneshot; timer-driven |
| `systemd/rumaq-scraper.timer` | `/etc/systemd/system/rumaq-scraper.timer` | 23:00 UTC; **not enabled** (go-live switch) |
| `systemd/rumaq-scraper-selfcheck.service` | `/etc/systemd/system/rumaq-scraper-selfcheck.service` | Post-deploy health check |
| `systemd/rumaq-scraper-agent.service` | `/etc/systemd/system/rumaq-scraper-agent.service` | Idle poller; restarted by vps-deploy |
| `bin/rumaq-scraper-ingest-url` | `/usr/local/sbin/rumaq-scraper-ingest-url` | Root-only repair from `render.env` |
| `deploy.conf` | `/etc/vps/deploy/rumaq.conf` (0600) | Swap code, preserve `browsers/`, run self-check |
| `sudoers/rumaq-scraper-deploy` | `/etc/sudoers.d/rumaq-scraper-deploy` | `vps-deploy rumaq` + read-only diagnostics |
| `env/*.example` | never installed | Templates for `/etc/rumaq-scraper/{env,render.env}` |

## State and browsers

- `/var/lib/rumaq-scraper` (service user, 0750) holds novelty hashes, the
  embedding cache, the publish outbox and `status.json`. It is outside the
  deployed tree and is never touched by a deploy.
- `/srv/rumaq-scraper` (deploy identity) is the code tree. `browsers/` inside it
  is the Chromium revision that matches the shipped `playwright-core`; it is
  revision-managed, not code, so `vps-deploy` preserves it across the swap.

## Go-live

The timer is not enabled by this repository. Enabling it spends Gemini quota
on every nightly run, so it is a recorded operator decision, not a manifest side
effect; the owner verifies it is disabled before go-live:

```sh
sudo systemctl enable --now rumaq-scraper.timer
# and set RUMAQ_PUBLISH=true in /etc/rumaq-scraper/env
```

See `docs/DEPLOY.md` for the full bootstrap.
