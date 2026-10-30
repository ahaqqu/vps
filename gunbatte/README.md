# gunbatte/ — GUNBATTE ROYALE host configuration

One long-running game service and one static marketing site on the shared
nginx. This directory owns the unit, the nginx template, the add-only nginx
reconcile helper, the deploy identity's grant, the deploy contract, and the
directories the app needs. The code itself (binary, viewer, website) is the
deploy artifact; `ladder.db` and `replays/` are state.

## Layout

| Path | Installed as | Notes |
| --- | --- | --- |
| `systemd/gunbatte.service` | `/etc/systemd/system/gunbatte.service` (rendered) | Binds `127.0.0.1:__GUNBATTE_PORT__`, systemd-sandboxed |
| `nginx/gunbatte.conf` | `/etc/nginx/sites-available/gunbatte.conf` (once) | HTTP-only; certbot adds TLS in place |
| `nginx/reconcile-limits.sh` | `/usr/local/sbin/gunbatte-nginx-reconcile` | Root-only, add-only reconcile of an installed site |
| `sudoers/gunbatte-deploy` | `/etc/sudoers.d/gunbatte-deploy` | `vps-deploy gunbatte` plus bounded `start`/`stop`/`restart`/`status` for `gunbatte.service` |
| `deploy.conf` | `/etc/vps/deploy/gunbatte.conf` (rendered, 0600) | Service, health `/ladder`, state preserved |
| `env/proxy.env.example` | never installed | Template for `/etc/gunbatte/proxy.env` |

## Deploy shape

The artifact is a tar.gz of `gunbatte-server`, `viewer/dist/` and `website/`.
`vps-deploy gunbatte` creates a fresh root-owned staging tree under
`/srv/gunbatte.vps-staging` (never inside a deploy identity's home), moves the
current tree to `${GUNBATTE_DIR}.previous`, moves the new tree in, carries
`ladder.db` and `replays/` across from the previous tree, publishes `website/`
to the world-readable web root, restarts `gunbatte.service`, and health-checks
`/ladder`. On failure it puts the previous tree (and its state) back and
restarts. `vps-deploy gunbatte --rollback` restores the previous tree.

The same grant allows the four bounded service verbs (`start`, `stop`,
`restart`, `status`) for `gunbatte.service`. They act only on the `.service`
units this contract declares, refuse a timer, and cannot edit the unit, reload
systemd or change ingress/config — those remain PR-only in `ahaqqu/vps` and
reach the box through the root applier.

## Reconstruction caveat

`systemd/gunbatte.service` and `nginx/gunbatte.conf` are reconstructed from the
gunbatte repository and the documented live behaviour; the box's live bytes
were not read when this directory was migrated. The first apply rewrites the
unit (it is a `render` row) and leaves the site file alone (it is `once`).
Before the cutover, run the byte check and the deliberate restart in
`runbook/BOOTSTRAP.md` § 6a: compare `systemctl cat gunbatte.service` and the
rendered template, stop and report any mismatch, and only accept the restart
after the diff is understood. The live SHA-256 values observed during
preparation are recorded in that section.

## TLS rule

`nginx/gunbatte.conf` is installed once, HTTP-only, and certbot edits the live
file in place. The applier never rewrites it. A template change that must reach
the certbot-owned file uses the installed add-only helper:

```sh
sudo /usr/local/sbin/gunbatte-nginx-reconcile --dry-run
sudo /usr/local/sbin/gunbatte-nginx-reconcile
```

It inserts zones, the `/ws/*` locations, the body cap and the CSP header; it
never touches hostnames, TLS blocks or redirects, backs up outside
`sites-enabled/`, and restores the backup if `nginx -t` objects.
