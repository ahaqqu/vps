# dokumenq — DokumenQ file service host configuration

A self-hosted file/attachment service (signed HMAC URLs, quotas, audit):
apps authorize, subjects upload through signed URLs, nginx terminates TLS
and proxies to a loopback listener. Code:
[ahaqqu/DokumenQ](https://github.com/ahaqqu/DokumenQ); this directory owns
the [`manifest`](manifest) ([grammar](../docs/APPLIER.md)), the hardened
unit, the public vhost, the deploy contract and the bring-up script; the
reference shapes live in DokumenQ `deploy/`, these copies are the installed
truth.

| Path | Installed as |
| --- | --- |
| `systemd/dokumenq.service` | `/etc/systemd/system/dokumenq.service` (hardened floor §7.1, `LoadCredential=` secrets, `ReadWritePaths=/srv/dokumenq` the only writable path) |
| `nginx/dokumenq.conf` | `/etc/nginx/sites-available/dokumenq.conf` + `sites-enabled/` link (render: TLS paths from the env) |
| `deploy.conf` | `/etc/vps/deploy/dokumenq.conf` (single binary swapped into `/srv/dokumenq.app`, loopback `/v1/healthz` proof) |
| `sudoers/dokumenq-deploy` | `/etc/sudoers.d/dokumenq-deploy` — the deploy identity's whole grant |
| `bootstrap.sh` | not installed — the owner runs it on the box (below) |

`/etc/dokumenq/dokumenq.env` (root 0600, gated on every pass; `env/` holds
the template) and `/etc/dokumenq/secrets/` (`signing.key`, `subject-tag.key`,
`admin.token`; root 0600 each, read via `LoadCredential=`) are operator
inputs `bootstrap.sh` creates; `/srv/dokumenq` is the state root the unit
writes; `/srv/dokumenq.app` is the swapped binary tree.

## Bring-up and migration

    sudo dokumenq/bootstrap.sh pre-merge   # user, env, secrets, cert (DNS first)
    # merge the PR — the applier installs unit + vhost, enables the service
    sudo /var/lib/vps/repo/bin/bootstrap   # creates the dokumenq-deploy identity
    tar -czf dokumenq.tar.gz -C target/release dokumenq   # laptop, DokumenQ checkout
    rsync -a --partial dokumenq.tar.gz dokumenq-deploy@62.83.35.220:/srv/vps-incoming/
    ssh dokumenq-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy dokumenq'
    sudo dokumenq/bootstrap.sh verify      # healthz, doctor, public probe
    sudo dokumenq/bootstrap.sh register-app '{"allowed_origins":["https://rumaq.ahaqqu.com"]}'

Migrating to a new box is the same sequence: point DNS at the new box, then
BEFORE `pre-merge` rsync `/srv/dokumenq/` and `/etc/dokumenq/` across from
the machine you are leaving (its unit stopped) — the script keeps existing
files and adds only what is missing. Ownership is uid-based: on a box whose
`dokumenq` uid differs, `chown -R dokumenq:dokumenq /srv/dokumenq` after the
rsync (the state root must stay owned by the service user). The step-by-step owner sequence lives
in RumaQ's `docs/MANUAL_ACTIONS.md` (DQ-A…F).
