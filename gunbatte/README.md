# gunbatte — GUNBATTE ROYALE host configuration

A game service and static marketing site behind the shared nginx. Code:
[ahaqqu/gunbatte](https://github.com/ahaqqu/gunbatte); `manifest` is the contract ([grammar](../docs/APPLIER.md)).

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
and health-checks `/ladder`; `--rollback` restores the previous tree ([DEPLOY](../docs/DEPLOY.md), [ACCESS](../docs/ACCESS.md)). The four verbs are bounded to `gunbatte.service`; a timer or another app is refused.

## Env and TLS

`/etc/gunbatte/proxy.env` is root-only (`root:root 0600`) and renders the unit,
site and deploy config. The live site file is `once`; certbot owns its TLS half,
so changes are add-only: `gunbatte-nginx-reconcile` inserts zones, `/ws/*`, the
body cap and CSP, never hostnames/TLS/redirects, and restores its backup if
`nginx -t` fails. Dry-run, then apply:

    sudo /usr/local/sbin/gunbatte-nginx-reconcile --dry-run
    sudo /usr/local/sbin/gunbatte-nginx-reconcile
Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [RESOURCES](../docs/RESOURCES.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
