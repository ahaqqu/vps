# autq — AutQ identity provider host configuration (production)

The central OIDC IdP for the ahaqqu.com fleet: Google sign-in in exactly one
place, SSO by redirects, RS256 tokens. Code:
[ahaqqu/AutQ](https://github.com/ahaqqu/AutQ); this directory owns the
[`manifest`](manifest) ([grammar](../docs/APPLIER.md)), the hardened unit,
the public vhost, the deploy contract, the bring-up script and the
**directories of both instances** — a hyphenated project name cannot declare
dir rows, so [autq-staging](../autq-staging/README.md) installs only its
artifacts. The reference shapes live in AutQ `deploy/`, these copies are the
installed truth.

| Path | Installed as |
| --- | --- |
| `systemd/autq.service` | `/etc/systemd/system/autq.service` (hardened floor, `LoadCredential=` secrets, `ReadWritePaths=/var/lib/autq` the only writable path) |
| `nginx/autq.conf` | `/etc/nginx/sites-available/autq.conf` + `sites-enabled/` link (render: TLS paths from the env) |
| `deploy.conf` | `/etc/vps/deploy/autq.conf` (single binary swapped into `/srv/autq.app`, loopback `/healthz` proof) |
| `sudoers/autq-deploy` | `/etc/sudoers.d/autq-deploy` — the deploy identity's whole grant |
| `systemd/autq-backup.*` + `backup/autq-backup.sh` | nightly restic of BOTH instances' SQLite (03:40) → `/usr/local/sbin/autq-backup`; keys never backed up (D19); `/etc/autq/backup.env` is owner-pasted (template `env/backup.env.example`) |
| `systemd/autq-probe.*` + `probe/autq-probe.sh` | hourly no-login probe of production → `/usr/local/sbin/autq-probe`; alert = failed unit |
| `bootstrap.sh` | not installed — the owner runs it on the box (below), for both instances |

`/etc/autq/autq.env` (root 0600, gated every pass; `env/` holds the
template), `/etc/autq/secrets/` (keys, HMAC key, admin token, Google secret;
root 0600 each via `LoadCredential=`) and the SQLite state root
`/var/lib/autq` are operator inputs `bootstrap.sh` creates; `/srv/autq.app`
is the swapped binary tree. Staging mirrors all of it (`autq-staging`,
`/srv/autq-staging.app`, port 8091) — the instances share no keys, database,
admin token, Google client or service account (AutQ D8).

## Bring-up

    # Cloudflare DNS first: A 'autq' -> 62.83.35.220, DNS-only (grey cloud)
    sudo autq/bootstrap.sh prod pre-merge   # user, env, secrets, cert, client id
    # merge the PR — the applier installs unit + vhost, enables the service
    sudo /var/lib/vps/repo/bin/bootstrap    # creates the autq-deploy identity
    # laptop, AutQ checkout — build in Debian 12 to match the box's glibc:
    docker run --rm -v "$PWD":/src -w /src rust:1-bookworm cargo build --release
    tar -czf autq.tar.gz -C target/release autq
    rsync -a --partial autq.tar.gz autq-deploy@62.83.35.220:/srv/vps-incoming/
    ssh autq-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy autq'
    sudo autq/bootstrap.sh prod verify      # healthz, doctor, public probe
    sudo autq/bootstrap.sh prod register-app '{"client_id":"…","kind":"rp","redirect_uris":["…"]}'

Smoke gates before any promote: run the staging instance first
(`autq/bootstrap.sh staging pre-merge` + the
[autq-staging](../autq-staging/README.md) contract), then AutQ
`docs/STAGING.md`.
