# rumaq/ — RumaQ scraper host configuration

A headless nightly price scrape and a long-lived Scrape Now agent on the shared
box. No inbound listener, no nginx site: the scraper posts a price snapshot to
the RumaQ Worker. This directory owns the units, the deploy contract, the
deploy identity's grant, the single env template, and the directories.

## Layout

| Path | Installed as | Notes |
| --- | --- | --- |
| `systemd/rumaq-scraper.service` | `/etc/systemd/system/rumaq-scraper.service` | Nightly oneshot; timer-driven; reads `/etc/rumaq/scraper.env` |
| `systemd/rumaq-scraper.timer` | `/etc/systemd/system/rumaq-scraper.timer` | 23:00 UTC; **live and enabled** (production scrape) |
| `systemd/rumaq-scraper-selfcheck.service` | `/etc/systemd/system/rumaq-scraper-selfcheck.service` | Post-deploy health check; same env file |
| `systemd/rumaq-scraper-agent.service` | `/etc/systemd/system/rumaq-scraper-agent.service` | Idle poller; restarted by vps-deploy; same env file |
| `deploy.conf` | `/etc/vps/deploy/rumaq.conf` (0600) | Swap code, preserve `browsers/`, run self-check |
| `sudoers/rumaq-deploy` | `/etc/sudoers.d/rumaq-deploy` | `vps-deploy rumaq` plus bounded service verbs for `rumaq-scraper-agent.service`; the live timer is refused |
| `env/scraper.env.example` | never installed | The single template for `/etc/rumaq/scraper.env`; ships `RUMAQ_INGEST_URL=CHANGE_ME` |

## The single env file

`/etc/rumaq/scraper.env` is the only root-only service environment. It holds
every variable the scraper reads: `GEMINI_API_KEY`, `RUMAQ_INGEST_URL`,
`RUMAQ_INGEST_SECRET`, the live `RUMAQ_PUBLISH=true` switch and any optional
overrides. The three units source it before dropping to the service user; the
deploy identity cannot read it. The template ships `CHANGE_ME` for the ingest
URL, so a copied-but-unedited file refuses the apply.

The owner creates the file once, or moves the live file into place at the
cutover described in `runbook/BOOTSTRAP.md`; the applier never installs or
rewrites an env file. The runbook bridges the old path during the move so the
installed units keep working until the apply installs the new ones, and keeps
that bridge through a failed pass or rollback. No helper rewrites
`RUMAQ_INGEST_URL`: a URL repair is a root edit of the same file, and
`RUMAQ_PUBLISH` is never reset from the template.

## State and browsers

- `/var/lib/rumaq-scraper` (service user, 0750) holds novelty hashes, the
  embedding cache, the publish outbox and `status.json`. It is outside the
  deployed tree and is never touched by a deploy.
- `/srv/rumaq-scraper` (service user, 0755) is the code tree; only `browsers/`
  inside it is `rumaq-deploy`-owned, so the deploy identity cannot rewrite the
  code it ships directly. `browsers/` is the Chromium revision that matches the
  shipped `playwright-core`; it is revision-managed, not code, so `vps-deploy`
  preserves it across the swap.

## The legacy artifacts this phase retires

The manifest declares three hash-pinned `retire|` rows:

- `/etc/sudoers.d/rumaq-scraper-deploy`, the fifth fragment written by RumaQ's
  old installer for the shared `kajianq-deploy` account; it granted the nightly
  start/reset, the agent restart and the old ingest-url helper.
- `/usr/local/sbin/rumaq-scraper-ingest-url`, the root-only helper that copied
  the URL out of `render.env` into the service env.
- `/etc/rumaq-scraper/render.env`, the separate canonical-URL file the helper
  read.

Each row deletes its file on the first apply only while the bytes still hash to
the pinned sha256; a mismatch aborts the pass and leaves the file alone. A
missing file is already retired, so the rows are no-ops after the first pass.
The retirements are journaled for rollback and the installed sudoers tree is
re-checked with `visudo -cf` after the grant is removed. The rows stay as
standing guards: re-running the old installer reinstalls its files, and the
next pass retires them again.

## Go-live (already on)

The nightly timer is **live production**: `enabled` and `active (waiting)`,
with `RUMAQ_PUBLISH=true` in `/etc/rumaq/scraper.env`. The manifest's `enable`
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
