# homepage/ — ahaqqu.com host configuration

The box's owner site: a static tree at `/srv/homepage`, served by one nginx
server block. This directory owns the host side of it — the site template, the
box-level nginx log rotation, the root-only render env template, the deploy
contract, and the deploy target's metadata. The content itself is deployed
through `vps-deploy` (see `docs/DEPLOY.md`).

## What is here

| Path | Installed as | Notes |
| --- | --- | --- |
| `nginx/homepage.conf` | `/etc/nginx/sites-available/homepage.conf` (once) | HTTP-only; certbot adds TLS in place |
| `logrotate/vps-nginx-logs` | `/etc/logrotate.d/vps-nginx-logs` | Box-level: every nginx log except kajianq's two |
| `deploy.conf` | `/etc/vps/deploy/homepage.conf` (rendered, 0600) | Static target, HTTP health check |
| `env/proxy.env.example` | never installed | Template for the root-only `/etc/homepage/proxy.env` |
| `manifest` | — | The applier's whole input |

## The TLS rule

The nginx site is installed **once**, HTTP-only. `certbot --nginx` then edits
the live file to add the 443 blocks and redirects; the applier never rewrites it,
because that would discard certbot's edits. A template change is a deliberate
operator action: render the new file, install it, then re-run certbot. The exact
procedure is in `docs/DEPLOY.md` § Changing a once-installed site.

## What is not here

- The site's HTML/CSS/JS: it is the deploy artifact, not host configuration.
- The real domain: `HOMEPAGE_DOMAIN` lives in `/etc/homepage/proxy.env`.
- Any TLS certificate or private key path: certbot owns the TLS half of the
  live site file.
