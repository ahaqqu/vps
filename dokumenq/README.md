# dokumenq — DokumenQ file service host configuration

A self-hosted file/attachment service (signed HMAC URLs, quotas, audit):
apps authorize, subjects upload through signed URLs, nginx terminates TLS
and proxies to a loopback listener. Code:
[ahaqqu/DokumenQ](https://github.com/ahaqqu/DokumenQ); this directory owns
the [`manifest`](manifest) ([grammar](../docs/APPLIER.md)), the hardened
unit and the public vhost. The reference shapes live in DokumenQ `deploy/`;
these copies are the installed truth.

| Path | Installed as |
| --- | --- |
| `systemd/dokumenq.service` | `/etc/systemd/system/dokumenq.service` (hardened floor §7.1, `LoadCredential=` secrets, `ReadWritePaths=/srv/dokumenq` the only writable path) |
| `nginx/dokumenq.conf` | `/etc/nginx/sites-available/dokumenq.conf` + the `sites-enabled/` link (render kind: TLS paths from the env; certbot `certonly --webroot`, never edits in place) |

## Env, state and secrets

- `/etc/dokumenq/dokumenq.env` (root 0600) — non-secret config; the applier
  gates it every pass, `env/` holds the template.
- `/etc/dokumenq/secrets/` (root 0700) — `signing.key`, `subject-tag.key`,
  `admin.token` (root 0600 each); created by the owner on the box, never
  committed, never rendered — the unit reads them via `LoadCredential=`.
- `/srv/dokumenq` — the single self-contained state root (§7.2); the only
  path the unit can write.

## First deploy

The manifest enables but does not start the service: boot is the owner's
explicit step after the binary (`/usr/local/bin/dokumenq`) and the secrets
exist. Binary shipping gets its own deploy contract (deploy.conf + sudoers +
a `dokumenq-deploy` identity) in a follow-up PR — until then there is
deliberately no second writer. The step-by-step sequence lives in RumaQ's
`docs/MANUAL_ACTIONS.md` (DQ-A…F).
