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
| `sudoers/rumaq-deploy` | `/etc/sudoers.d/rumaq-deploy` | `vps-deploy rumaq` plus bounded service verbs for `rumaq-scraper-agent.service`; the live timer is refused |
| `env/*.example` | never installed | Templates for `/etc/rumaq-scraper/{env,render.env}`; `render.env` ships `CHANGE_ME`, not a URL |

## State and browsers

- `/var/lib/rumaq-scraper` (service user, 0750) holds novelty hashes, the
  embedding cache, the publish outbox and `status.json`. It is outside the
  deployed tree and is never touched by a deploy.
- `/srv/rumaq-scraper` (service user, 0755) is the code tree; only `browsers/`
  inside it is `rumaq-deploy`-owned, so the deploy identity cannot rewrite the
  code it ships directly. `browsers/` is the Chromium revision that matches the
  shipped `playwright-core`; it is revision-managed, not code, so `vps-deploy`
  preserves it across the swap.

## The legacy grant this phase retires

The box still carries RumaQ's old `/etc/sudoers.d/rumaq-scraper-deploy`, written
by RumaQ's installer and granting the shared `kajianq-deploy` account six root
commands. This manifest's `retire|` row removes that exact file on the first
apply, only while its bytes hash to the pinned sha256; a mismatch aborts the
pass and leaves it alone. The retirement is journaled for rollback and the
installed sudoers tree is re-checked with `visudo -cf` afterwards. The row stays
as a standing guard: re-running the old installer reinstalls the file, and the
next pass retires it again.

## Go-live (already on)

The nightly timer is **live production**: `enabled` and `active (waiting)`,
with `RUMAQ_PUBLISH=true` in `/etc/rumaq-scraper/env`. The manifest's `enable`
row converges that state, and `runbook/BOOTSTRAP.md` § 3b/§ 6 records the next
elapse before the first apply and verifies it did not move. There is no
enable/disable step in this repository: changing that state is a deliberate
operator change, and the env file must never be reset from the template.

The timer is outside the deploy identity's service verbs: the helper refuses
every `.timer`, so `start`, `stop`, `restart` and `status` can never touch
`rumaq-scraper.timer`. The identity's bounded surface is
`rumaq-scraper-agent.service`, and ingress/config changes stay PR-only in
`ahaqqu/vps` through the root applier.

See `docs/DEPLOY.md` for the full bootstrap.
