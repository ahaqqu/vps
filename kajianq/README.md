# kajianq — KajianQ host configuration

Everything the box needs to serve KajianQ that is not application code: nginx
site, units, timers, log rotation, Postgres and journald posture, the deploy
contract and grant, the backup marker and env templates. Code and deploy:
[ahaqqu/KajianQ](https://github.com/ahaqqu/KajianQ).

| Path | Installed as |
| --- | --- |
| `manifest` | — (the whole contract; [grammar](../docs/APPLIER.md)); also declares the nginx spill dirs under `/var/lib/kajianq` |
| `deploy.conf` | `/etc/vps/deploy/kajianq.conf` (root:root 0600) |
| `nginx/kajianq.conf` | `/etc/nginx/sites-available/kajianq.conf`, cert-only pattern |
| `systemd/*` | `/etc/systemd/system/` — API, cron (03:17) and backup (03:15) units |
| `logrotate/`, `postgres/`, `journald/` | `/etc/logrotate.d/`, Postgres and journald drop-ins |
| `sudoers/kajianq-deploy` | `/etc/sudoers.d/kajianq-deploy` |

## Deploy

The [deploy workflow](https://github.com/ahaqqu/KajianQ/blob/main/.github/workflows/deploy-vps.yml)
uploads the artifact as `kajianq-deploy` to `/srv/vps-incoming/kajianq.tar.gz`
and runs `sudo -n /usr/local/sbin/vps-deploy kajianq`: the helper swaps
`/srv/kajianq` to `root:root 755`, restarts `kajianq-api.service`, health-checks
`/v1/health` and rolls back on failure. The grant is the helper's deploy and
rollback, its four service verbs on `kajianq-api.service`, the post-swap
`systemctl start kajianq-cron.service`, and `nginx -t` + `certbot certificates`
for the doctor. Contract: [DEPLOY](../docs/DEPLOY.md).

## Env and TLS

`/etc/kajianq/{proxy,api,backup}.env` are root-only (`root:root 0600`) and never
committed; `deploy.env` lives on the deploying machine. The site is cert-only:
certbot edits no server block, so this template stays authoritative and may be
overwritten ([RESOURCES](../docs/RESOURCES.md) shared rules).

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [DEPLOY](../docs/DEPLOY.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
