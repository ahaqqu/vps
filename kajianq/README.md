# kajianq — KajianQ host configuration

Everything the box needs to serve KajianQ that is not application code: nginx
site, units and timers, log rotation, Postgres posture, journald retention, the
deploy grant, the backup marker and env templates. Code and deploy:
[ahaqqu/KajianQ](https://github.com/ahaqqu/KajianQ).

| Path | Installed as |
| --- | --- |
| `manifest` | — (the whole contract; [grammar](../docs/APPLIER.md)) |
| `nginx/kajianq.conf` | `/etc/nginx/sites-available/kajianq.conf`, cert-only pattern |
| `systemd/kajianq-api.service` | `/etc/systemd/system/kajianq-api.service` |
| `systemd/kajianq-cron.*`, `kajianq-backup.*` | units + timers (03:17 / 03:15) |
| `logrotate/kajianq-proxy`, `kajianq-postgres` | `/etc/logrotate.d/` |
| `postgres/99-kajianq.conf`, `journald/kajianq.conf` | server drop-ins |
| `sudoers/kajianq-deploy` | `/etc/sudoers.d/kajianq-deploy` |

## Deploy

KajianQ's deploy stays in its own repository and uses its legacy identity. The
[deploy workflow](https://github.com/ahaqqu/KajianQ/blob/main/.github/workflows/deploy-vps.yml)
runs as `kajianq-deploy`, whose grant is exactly `systemctl restart
kajianq-api.service`, `systemctl start kajianq-cron.service`, `nginx -t` and
`certbot certificates`; no `vps-deploy`. Keep every installed file byte-identical
to KajianQ's `provision/vps/` copy, comments included: a comment edit changes the
mtime its deploy compares and reddens it ([ACCESS](../docs/ACCESS.md)).

## Env and TLS

`/etc/kajianq/{proxy,api,backup}.env` are root-only (`root:root 0600`) and never
committed; `deploy.env` lives on the deploying machine. The site is cert-only:
certbot edits no server block, so this template stays authoritative and may be
overwritten ([RESOURCES](../docs/RESOURCES.md) shared rules).

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [DEPLOY](../docs/DEPLOY.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
