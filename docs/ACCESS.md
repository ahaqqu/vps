# ACCESS — every identity that can reach the box

One page per principal: the human owner, the machine keys, the deploy
identities, the service accounts, the exact commands each may run, and what each
can never touch. The inventory is [RESOURCES](RESOURCES.md), the deploy contract
is [DEPLOY](DEPLOY.md), and how host files arrive is [APPLIER](APPLIER.md).

The box is `v2202609422570524352` (`62.83.35.220`). One identity per app: a
repository key can run only its own `vps-deploy <app>`. Ingress and host
configuration stay PR-only through this repository and the root applier.

## Identities

| Identity | Kind | Created / held by | Login | Sudo |
| --- | --- | --- | --- | --- |
| `ahaqqu` | human owner/admin | box install; SSH key + password | yes, the only human | full, interactive |
| root applier key | machine credential | `/etc/vps/deploy.key`, read-only GitHub deploy key | only through `vps-apply.service` | root already |
| `homepage-deploy` | deploy identity | `bin/bootstrap` (`vps/identities`) + homepage's key | key only, no password | `/etc/sudoers.d/homepage-deploy`: `vps-deploy homepage` + four verbs + diagnostics |
| `gunbatte-deploy` | deploy identity | `bin/bootstrap` + gunbatte's key | key only, no password | `/etc/sudoers.d/gunbatte-deploy`: `vps-deploy gunbatte` + four verbs for `gunbatte.service` + diagnostics |
| `rumaq-deploy` | deploy identity | `bin/bootstrap` + RumaQ's key | key only, no password | `/etc/sudoers.d/rumaq-deploy`: `vps-deploy rumaq` + four verbs for `rumaq-scraper-agent.service` + diagnostics |
| `kajianq-deploy` | KajianQ deploy identity; gunbatte's service user | `bin/bootstrap` + KajianQ's key | key only, no password | `/etc/sudoers.d/kajianq-deploy`: `vps-deploy kajianq` deploy and `--rollback` + four verbs for `kajianq-api.service` + `systemctl start kajianq-cron.service` + diagnostics |
| `dokumenq-deploy` | deploy identity | `bin/bootstrap` + DokumenQ's key | key only, no password | `/etc/sudoers.d/dokumenq-deploy`: `vps-deploy dokumenq` + four verbs for `dokumenq.service` + diagnostics |
| `autq-deploy` | deploy identity | `bin/bootstrap` + AutQ's key | key only, no password | `/etc/sudoers.d/autq-deploy`: `vps-deploy autq` + four verbs for `autq.service` + diagnostics |
| `autq-staging-deploy` | deploy identity | `bin/bootstrap` + AutQ's staging key | key only, no password | `/etc/sudoers.d/autq-staging-deploy`: `vps-deploy autq-staging` + four verbs for `autq-staging.service` + diagnostics |
| `rumaq-app-deploy` | deploy identity | `bin/bootstrap --identity` + RumaQ v2's key | key only, no password | `/etc/sudoers.d/rumaq-app-deploy`: `vps-deploy rumaq-app` + four verbs for the two v2 app units; no diagnostics |

Deploy identities are members of `vps-upload`, which owns `/srv/vps-incoming`
(2775). Any member can replace another app's upload file, but the helper refuses
an artifact whose owner is not `upload_user`: replacing a file is not deploying it.

## The owner and the root applier key

`ahaqqu` is the only identity that bootstraps, changes secrets, installs packages or edits files by hand; it is also the break-glass path.

```sh
ssh ahaqqu@62.83.35.220
sudo -i
sudo /usr/local/sbin/vps-apply [--status|--rollback]
sudo /usr/local/sbin/vps-deploy <app> [--rollback|start|stop|restart|status]
sudo systemctl status|restart|enable ...
sudo certbot certificates
```

The owner key and password are not in GitHub or CI, and no workflow may assume
them. `/etc/vps/deploy.key` is a dedicated Ed25519 key with **read-only** access
to `ahaqqu/vps` (a GitHub deploy key, "Allow write access" unchecked).
`vps-apply.service` runs as root on the timer; it can fetch and install `main`, never push, merge, or apply a commit that is not on it.

## Deploy identities and grants

`bin/bootstrap` creates each account from `vps/identities` with an empty
`authorized_keys` and adds it to `vps-upload`; the applier installs each app's
`*/sudoers/<identity>` fragment after `visudo -cf` accepts it. A grant names one
account, one `vps-deploy <app>` (deploy and `--rollback`), the app's four bounded
service verbs and the two read-only doctor diagnostics (`nginx -t`, `certbot certificates`).
The v2 `rumaq-app-deploy` grant carries no diagnostics: the v2 deploy runs only the helper (no nginx site, no certbot lineage).

| Repository | CI secret / local key | Account | `authorized_keys` | Grant |
| --- | --- | --- | --- | --- |
| [ahaqqu/homepage](https://github.com/ahaqqu/homepage) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/homepage-deploy` | `homepage-deploy` | `/home/homepage-deploy/.ssh/authorized_keys` | `vps-deploy homepage` deploy/rollback + four verbs (all refuse: no units) + diagnostics |
| [ahaqqu/gunbatte](https://github.com/ahaqqu/gunbatte) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/gunbatte-deploy` | `gunbatte-deploy` | `/home/gunbatte-deploy/.ssh/authorized_keys` | `vps-deploy gunbatte` + four verbs for `gunbatte.service` + diagnostics |
| [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/rumaq-vps-deploy` | `rumaq-deploy` | `/home/rumaq-deploy/.ssh/authorized_keys` | `vps-deploy rumaq` + four verbs for `rumaq-scraper-agent.service` (never `rumaq-scraper.timer`) + diagnostics |
| [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ) | `RUMAQ_APP_DEPLOY_KEY` / `~/.ssh/rumaq-app-deploy` | `rumaq-app-deploy` | `/home/rumaq-app-deploy/.ssh/authorized_keys` | `vps-deploy rumaq-app` deploy/rollback + four verbs for `rumaq-web-api.service` + `rumaq-worker.service`; no diagnostics |
| [ahaqqu/KajianQ](https://github.com/ahaqqu/KajianQ) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/kajianq-deploy` | `kajianq-deploy` | `/home/kajianq-deploy/.ssh/authorized_keys` | `vps-deploy kajianq` deploy/rollback + four verbs for `kajianq-api.service` + `systemctl start kajianq-cron.service`, `nginx -t`, `certbot certificates` (the helper owns the API restart) |
| [ahaqqu/DokumenQ](https://github.com/ahaqqu/DokumenQ) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/dokumenq-deploy` | `dokumenq-deploy` | `/home/dokumenq-deploy/.ssh/authorized_keys` | `vps-deploy dokumenq` deploy/rollback + four verbs for `dokumenq.service` + diagnostics |
| [ahaqqu/AutQ](https://github.com/ahaqqu/AutQ) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/autq-deploy` | `autq-deploy` | `/home/autq-deploy/.ssh/authorized_keys` | `vps-deploy autq` deploy/rollback + four verbs for `autq.service` + diagnostics (production only) |
| [ahaqqu/AutQ](https://github.com/ahaqqu/AutQ) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/autq-staging-deploy` | `autq-staging-deploy` | `/home/autq-staging-deploy/.ssh/authorized_keys` | `vps-deploy autq-staging` deploy/rollback + four verbs for `autq-staging.service` + diagnostics (the staging first hop) |

Exact commands:

```sh
# homepage — deploy/rollback + four verbs; kind=static refuses every verb
sudo -n /usr/local/sbin/vps-deploy homepage
sudo -n /usr/local/sbin/vps-deploy homepage --rollback
sudo -n /usr/local/sbin/vps-deploy homepage start
sudo -n /usr/local/sbin/vps-deploy homepage stop
sudo -n /usr/local/sbin/vps-deploy homepage restart
sudo -n /usr/local/sbin/vps-deploy homepage status
# gunbatte — the verbs are bounded to gunbatte.service
sudo -n /usr/local/sbin/vps-deploy gunbatte
sudo -n /usr/local/sbin/vps-deploy gunbatte --rollback
sudo -n /usr/local/sbin/vps-deploy gunbatte start
sudo -n /usr/local/sbin/vps-deploy gunbatte stop
sudo -n /usr/local/sbin/vps-deploy gunbatte restart
sudo -n /usr/local/sbin/vps-deploy gunbatte status
# rumaq — bounded to rumaq-scraper-agent.service; the paused timer is refused
sudo -n /usr/local/sbin/vps-deploy rumaq
sudo -n /usr/local/sbin/vps-deploy rumaq --rollback
sudo -n /usr/local/sbin/vps-deploy rumaq start
sudo -n /usr/local/sbin/vps-deploy rumaq stop
sudo -n /usr/local/sbin/vps-deploy rumaq restart
sudo -n /usr/local/sbin/vps-deploy rumaq status
# rumaq-app — the v2 contract; no diagnostics follow it
sudo -n /usr/local/sbin/vps-deploy rumaq-app
sudo -n /usr/local/sbin/vps-deploy rumaq-app --rollback
sudo -n /usr/local/sbin/vps-deploy rumaq-app start
sudo -n /usr/local/sbin/vps-deploy rumaq-app stop
sudo -n /usr/local/sbin/vps-deploy rumaq-app restart
sudo -n /usr/local/sbin/vps-deploy rumaq-app status
# kajianq — deploy/rollback + four verbs, then the post-swap cron proof
sudo -n /usr/local/sbin/vps-deploy kajianq
sudo -n /usr/local/sbin/vps-deploy kajianq --rollback
sudo -n /usr/local/sbin/vps-deploy kajianq start
sudo -n /usr/local/sbin/vps-deploy kajianq stop
sudo -n /usr/local/sbin/vps-deploy kajianq restart
sudo -n /usr/local/sbin/vps-deploy kajianq status
sudo -n /usr/bin/systemctl start kajianq-cron.service
# dokumenq — bounded to dokumenq.service; the helper proves the loopback healthz
sudo -n /usr/local/sbin/vps-deploy dokumenq
sudo -n /usr/local/sbin/vps-deploy dokumenq --rollback
sudo -n /usr/local/sbin/vps-deploy dokumenq start
sudo -n /usr/local/sbin/vps-deploy dokumenq stop
sudo -n /usr/local/sbin/vps-deploy dokumenq restart
sudo -n /usr/local/sbin/vps-deploy dokumenq status
# autq — bounded to autq.service; never touches the staging instance
sudo -n /usr/local/sbin/vps-deploy autq
sudo -n /usr/local/sbin/vps-deploy autq --rollback
sudo -n /usr/local/sbin/vps-deploy autq start
sudo -n /usr/local/sbin/vps-deploy autq stop
sudo -n /usr/local/sbin/vps-deploy autq restart
sudo -n /usr/local/sbin/vps-deploy autq status
# autq-staging — the first hop of every AutQ release; its own identity
sudo -n /usr/local/sbin/vps-deploy autq-staging
sudo -n /usr/local/sbin/vps-deploy autq-staging --rollback
sudo -n /usr/local/sbin/vps-deploy autq-staging start
sudo -n /usr/local/sbin/vps-deploy autq-staging stop
sudo -n /usr/local/sbin/vps-deploy autq-staging restart
sudo -n /usr/local/sbin/vps-deploy autq-staging status
# the shared doctor gate (read-only); the KajianQ, RumaQ, gunbatte, dokumenq and autq deploys run it
sudo -n /usr/sbin/nginx -t
sudo -n /usr/bin/certbot certificates
# unprivileged: upload the artifact and run the shared sweep
rsync -a app.tar.gz <identity>@62.83.35.220:/srv/vps-incoming/<app>.tar.gz
bash /srv/vps-ops/doctor.sh
```

A service verb reads the app's root-installed `/etc/vps/deploy/<app>.conf` and
acts only on the `.service` units its `units=` line declares; a `.timer` is
refused, an app with no units (homepage) refuses every verb, and `status` exits
0 when it queried the unit. Full semantics: [DEPLOY § Service verbs](DEPLOY.md#service-verbs).

## Service accounts

| Account | Runs | Env | Can never |
| --- | --- | --- | --- |
| `kajianq` | `kajianq-api.service` (Bun), reads `/srv/kajianq` read-only, Postgres role `kajianq` on loopback | `/etc/kajianq/api.env`, systemd-supplied | sudo, read another app's env or tree, bind a public interface |
| `rumaq-scraper` | nightly oneshot, self-check, Scrape Now agent; owns `/srv/rumaq-scraper`, writes only `/var/lib/rumaq-scraper` | `/etc/rumaq/scraper.env` | sudo, write another app's files, touch `/etc` |
| `www-data` | nginx workers; reads `/srv/homepage`, `/srv/gunbatte/website`, `/srv/kajianq/web`; writes only its own logs | — | shell, sudo, read a 0700 tree |
| `dokumenq` | `dokumenq.service` (Rust binary from `/srv/dokumenq.app`); owns `/srv/dokumenq` | `/etc/dokumenq/dokumenq.env`, systemd-supplied credentials | sudo, read another app's env or tree, bind a public interface (loopback listeners only) |
| `autq` | `autq.service` (Rust binary from `/srv/autq.app`); owns `/var/lib/autq` | `/etc/autq/autq.env`, systemd-supplied credentials | sudo, read another app's env or tree, bind a public interface (loopback listeners only) |
| `autq-staging` | `autq-staging.service` (Rust binary from `/srv/autq-staging.app`); owns `/var/lib/autq-staging` | `/etc/autq-staging/autq-staging.env`, systemd-supplied credentials | sudo, read another app's env or tree (production's identity store included), bind a public interface (loopback listeners only) |

## Security boundary

Merge rights to this repository equal root on the box: the applier installs
whatever `main` says, including the sudoers grant and units. Review is the
load-bearing control; validation and rollback bound accidents, not malice.

Branch protection is a recorded decision, not an assumption: GitHub refuses
protection/rulesets for this private repository on the current plan
(`Upgrade to GitHub Pro`). The applier and `bin/bootstrap` probe it and refuse to
arm the timer unless it answers `enforced` or the operator passes
`--accept-unprotected` (recorded in `/var/lib/vps/protection`, repeated by `--status`).
Three ways forward: make the repository public (free protection,
public configuration); pay for GitHub Pro or an org plan; or accept that merge
rights equal root, with one writer and a rule never to push to `main`.
`CODEOWNERS` routes each directory and the deploy key is read-only.

**Residual risks, stated rather than hidden:**

- gunbatte runs as `kajianq-deploy` (its state dir is in that identity's home), so a compromised process
  gets that account's unprivileged access, its `vps-deploy kajianq` grant, the cron start and diagnostics — no raw restart.
  The sandbox bounds it; a separate gunbatte account is the revisit trigger.
- The homepage target is root-owned; only `vps-deploy` writes it ([DEPLOY](DEPLOY.md#current-boundaries)).
- `/srv/rumaq-scraper` is owned by `rumaq-scraper`; only `browsers/` is `rumaq-deploy`-owned, and the helper still owns the swap.

## What the box can never be asked to do

- Accept a deploy as `root` from a repository key, or run one repository's key as another app's deploy identity.
- Install a host file not declared in a `*/manifest` at the verified commit.
- Give a service account sudo, a login shell or a shared credential, or let one app read another app's env, state, database or deployed tree.
- Write `/etc` through `vps-deploy` (its path denylist refuses it), or widen an
  identity beyond its own `vps-deploy <app>`, four bounded verbs and the
  diagnostics its fragment carries (the v2 `rumaq-app-deploy` grant has none);
  KajianQ's cron start is the only raw `systemctl` line in the
  allow-list, and any other is a regression.
- A deploy identity can never read `/etc/*/*.env`, `/etc/vps/deploy.key` or
  `/etc/vps/deploy/*.conf` (the helper reads the contract and no verb takes a
  path argument), nor run an arbitrary sudo command, a root shell or
  `systemctl daemon-reload`, nor re-point `vps-deploy` at another app's config.
