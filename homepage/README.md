# homepage/ — ahaqqu.com host configuration

The box's owner site: a static tree at `/srv/homepage`, served by one nginx
server block. This directory owns the host side of it — the site template, the
root-only render env template, the deploy contract, the deploy grant, and the
deploy target's metadata. The content itself is deployed through `vps-deploy`
by `homepage-deploy` (see `docs/DEPLOY.md`). The target is `root:root 0755`, so
nginx reads it world-readable and no deploy identity owns the target directory;
the legacy homepage rsync as `kajianq-deploy` is not a writer after the first apply.
The box-level nginx log rotation is shared with gunbatte and lives in `host/`.

## What is here

| Path | Installed as | Notes |
| --- | --- | --- |
| `nginx/homepage.conf` | `/etc/nginx/sites-available/homepage.conf` (once) | HTTP-only; certbot adds TLS in place |
| `deploy.conf` | `/etc/vps/deploy/homepage.conf` (rendered, 0600) | Static root-owned target, HTTP health check |
| `sudoers/homepage-deploy` | `/etc/sudoers.d/homepage-deploy` (0440) | The deploy identity may run only `vps-deploy homepage`; the grant also names the four service verbs, which refuse because this contract declares no units |
| `env/proxy.env.example` | never installed | Template for the root-only `/etc/homepage/proxy.env` |
| `manifest` | — | The applier's whole input |

## The deploy target

`/srv/homepage` is `root:root 0755`; the applier's `dir` row converges an
existing path to that posture on every pass, so the first apply changes the
legacy `ahaqqu:kajianq-deploy 2775` directory instead of skipping it. Only
`vps-deploy` writes the tree from then on; its first deploy replaces every
entry root-owned. The owner's key switch — append the
homepage repository's public key to `homepage-deploy`, point its deploy at the
account, prove one deploy, then remove the old `kajianq-deploy` line — is in
`docs/ACCESS.md` and `runbook/BOOTSTRAP.md` § 8a. The four service verbs are
granted to the identity but refuse: a `kind=static` contract declares no units.
Ingress and host configuration changes remain PR-only in `ahaqqu/vps` and reach
the box through the root applier.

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
