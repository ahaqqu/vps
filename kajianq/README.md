# kajianq — KajianQ host configuration

Everything the box needs to serve KajianQ that is not application code: nginx
site, units and timers, log rotation, Postgres posture, journald retention, the
deploy contract and grant, the backup marker and env templates. Code and deploy:
[ahaqqu/KajianQ](https://github.com/ahaqqu/KajianQ).

| Path | Installed as |
| --- | --- |
| `manifest` | — (the whole contract; [grammar](../docs/APPLIER.md)) |
| `deploy.conf` | `/etc/vps/deploy/kajianq.conf` (root:root 0600) |
| `nginx/kajianq.conf` | `/etc/nginx/sites-available/kajianq.conf`, cert-only pattern |
| `systemd/kajianq-api.service` | `/etc/systemd/system/kajianq-api.service` |
| `systemd/kajianq-cron.*`, `kajianq-backup.*` | units + timers (03:17 / 03:15) |
| `logrotate/kajianq-proxy`, `kajianq-postgres` | `/etc/logrotate.d/` |
| `postgres/99-kajianq.conf`, `journald/kajianq.conf` | server drop-ins |
| `sudoers/kajianq-deploy` | `/etc/sudoers.d/kajianq-deploy` |

## Deploy

The shared contract is installed at `/etc/vps/deploy/kajianq.conf` for target
`/srv/kajianq` and staging base `/srv/kajianq.vps-staging`; the [deploy workflow](https://github.com/ahaqqu/KajianQ/blob/main/.github/workflows/deploy-vps.yml)
still ships with rsync as `kajianq-deploy` until KajianQ's switch, when
`vps-deploy kajianq` takes over. Keep every installed file byte-identical to
KajianQ's `provision/vps/` copy, comments included: a comment edit changes the
mtime its deploy compares and reddens it ([ACCESS](../docs/ACCESS.md)).

## Env and TLS

`/etc/kajianq/{proxy,api,backup}.env` are root-only (`root:root 0600`) and never
committed; `deploy.env` lives on the deploying machine. The site is cert-only:
certbot edits no server block, so this template stays authoritative and may be
overwritten ([RESOURCES](../docs/RESOURCES.md) shared rules).

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [DEPLOY](../docs/DEPLOY.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
