# autq-staging — AutQ identity provider host configuration (staging)

The staging instance of the [AutQ](https://github.com/ahaqqu/AutQ) IdP
([production](../autq/README.md) lives in `autq/`; grammar:
[APPLIER](../docs/APPLIER.md)). Deploys land here FIRST via
`vps-deploy autq-staging`; the smoke gates (AutQ `docs/STAGING.md`:
repo suite, `autq-smoke` prober, full Playwright login against the staging
Google client) run against this instance, and only a green gate promotes
the same tree to production. It shares no key material, database, admin
token or Google client with production (AutQ D8).

| Path | Installed as |
| --- | --- |
| `systemd/autq-staging.service` | `/etc/systemd/system/autq-staging.service` (same hardened floor; its own user, credentials, state, port 8091) |
| `nginx/autq-staging.conf` | `/etc/nginx/sites-available/autq-staging.conf` + `sites-enabled/` link (render: TLS paths from the env) |
| `deploy.conf` | `/etc/vps/deploy/autq-staging.conf` (binary swapped into `/srv/autq-staging.app`, loopback `/healthz` proof) |
| `sudoers/autq-staging-deploy` | `/etc/sudoers.d/autq-staging-deploy` — the staging deploy identity's whole grant |

`/etc/autq-staging/autq-staging.env` (root 0600, `env/` holds the
template) and `/etc/autq-staging/secrets/` are operator inputs created by
`autq/bootstrap.sh staging pre-merge`; the `autq` manifest owns the
instance's directories.

## Bring-up

    # Cloudflare DNS first: A 'autq-staging' -> 62.83.35.220, DNS-only
    sudo autq/bootstrap.sh staging pre-merge   # env, secrets, cert, staging client id
    # merge the PR — the applier installs unit + vhost, enables the service
    sudo /var/lib/vps/repo/bin/bootstrap       # creates autq-staging-deploy
    # laptop, AutQ checkout (build in Debian 12 to match the box's glibc):
    docker run --rm -v "$PWD":/src -w /src rust:1-bookworm cargo build --release
    tar -czf autq-staging.tar.gz -C target/release autq
    rsync -a --partial autq-staging.tar.gz autq-staging-deploy@62.83.35.220:/srv/vps-incoming/
    ssh autq-staging-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy autq-staging'
    sudo autq/bootstrap.sh staging verify      # healthz, doctor, public probe
