# gunbatte — GUNBATTE ROYALE host configuration

A long-running game service and a static marketing site behind the shared
nginx. Code: [ahaqqu/gunbatte](https://github.com/ahaqqu/gunbatte); `manifest` is
the contract ([grammar](../docs/APPLIER.md)); `ladder.db`/`replays/` are state.

| Path | Installed as |
| --- | --- |
| `systemd/gunbatte.service` | `/etc/systemd/system/gunbatte.service` (rendered) |
| `nginx/gunbatte.conf` | `/etc/nginx/sites-available/gunbatte.conf`, `once-render` |
| `deploy.conf`, `sudoers/gunbatte-deploy` | `/etc/vps/deploy/gunbatte.conf` (0600), `/etc/sudoers.d/gunbatte-deploy` |
| `env/proxy.env.example` | template; live file `/etc/gunbatte/proxy.env` |

## Deploy

The [deploy workflow](https://github.com/ahaqqu/gunbatte/blob/main/.github/workflows/deploy.yml)
builds the server, viewer and website and uploads
`/srv/vps-incoming/gunbatte.tar.gz` as `gunbatte-deploy`, then runs:

    ssh gunbatte-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy gunbatte'

`vps-deploy` swaps `/home/kajianq-deploy/gunbatte` (keeping `ladder.db` and
`replays/`), publishes `website/` to `/srv/gunbatte/website`, restarts the unit
and health-checks `/ladder`; `--rollback` restores the previous tree. The four
bounded verbs act on `gunbatte.service`, never a timer or another app
([DEPLOY](../docs/DEPLOY.md), [ACCESS](../docs/ACCESS.md)).

## Env and TLS

`/etc/gunbatte/proxy.env` is root-only (`root:root 0600`) and renders the unit,
site and deploy config; its values live only on the box. `nginx/reconcile-limits.sh` installs as
`/usr/local/sbin/gunbatte-nginx-reconcile`; the live site file is `once`, so
certbot owns its TLS half and changes are add-only (`--dry-run`, then the script).

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [RESOURCES](../docs/RESOURCES.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
