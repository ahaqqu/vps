# homepage — ahaqqu.com host configuration

The VPS side of [ahaqqu.com](https://ahaqqu.com). Site source and build:
[ahaqqu/homepage](https://github.com/ahaqqu/homepage); this directory owns only
what lands on the box.

| Path | Installed as |
| --- | --- |
| `manifest` | — (the whole contract; [grammar](../docs/APPLIER.md)) |
| `nginx/homepage.conf` | `/etc/nginx/sites-available/homepage.conf`, `once-render` |
| `deploy.conf` | `/etc/vps/deploy/homepage.conf` (rendered, root:root 0600) |
| `sudoers/homepage-deploy` | `/etc/sudoers.d/homepage-deploy` |
| `env/proxy.env.example` | template; live file `/etc/homepage/proxy.env` |

## Deploy

The [deploy workflow](https://github.com/ahaqqu/homepage/blob/main/.github/workflows/deploy.yml)
builds the static tree, uploads `/srv/vps-incoming/homepage.tar.gz` as
`homepage-deploy`, then runs:

    ssh homepage-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy homepage'

`/srv/homepage` is `root:root 0755`: only `vps-deploy` writes it and nginx reads
it world-readable. The contract declares no units, so `start`, `stop`, `restart`
and `status` refuse; deploy and `--rollback` work. Contract `deploy.conf` and
[DEPLOY](../docs/DEPLOY.md); grants [ACCESS](../docs/ACCESS.md).

## Env and TLS

`/etc/homepage/proxy.env` is root-only (`root:root 0600`) and supplies the domain
the applier renders; its values live only on the box. The live site file is `once`: after the
first install certbot owns its TLS half, so a template change is an operator
action — render, install, re-run `certbot --nginx` — never an applier overwrite.

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md), [RESOURCES](../docs/RESOURCES.md), [BOOTSTRAP](../runbook/BOOTSTRAP.md).
