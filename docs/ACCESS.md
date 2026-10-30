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
| `kajianq-deploy` | KajianQ deploy identity; gunbatte's service user | box bootstrap; KajianQ's key | key only, no password | `/etc/sudoers.d/kajianq-deploy`: `vps-deploy kajianq` + four verbs for `kajianq-api.service` + four legacy commands (only the restart line goes at the switch) |

Deploy identities are members of `vps-upload`, which owns `/srv/vps-incoming`
(2775). Membership is upload-only: the helper refuses an artifact whose owner is
not the contract's `upload_user`, so one identity cannot deploy another app by
overwriting its upload file.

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
service verbs, and the two read-only doctor diagnostics (`nginx -t` and
`certbot certificates`).

| Repository | CI secret / local key | Account | `authorized_keys` | Grant |
| --- | --- | --- | --- | --- |
| [ahaqqu/homepage](https://github.com/ahaqqu/homepage) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/homepage-deploy` | `homepage-deploy` | `/home/homepage-deploy/.ssh/authorized_keys` | `vps-deploy homepage` deploy/rollback + four verbs (all refuse: no units) + diagnostics |
| [ahaqqu/gunbatte](https://github.com/ahaqqu/gunbatte) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/gunbatte-deploy` | `gunbatte-deploy` | `/home/gunbatte-deploy/.ssh/authorized_keys` | `vps-deploy gunbatte` + four verbs for `gunbatte.service` + diagnostics |
| [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/rumaq-vps-deploy` | `rumaq-deploy` | `/home/rumaq-deploy/.ssh/authorized_keys` | `vps-deploy rumaq` + four verbs for `rumaq-scraper-agent.service` (never `rumaq-scraper.timer`) + diagnostics |
| [ahaqqu/KajianQ](https://github.com/ahaqqu/KajianQ) | `VPS_DEPLOY_SSH_KEY` / `~/.ssh/kajianq-deploy` | `kajianq-deploy` | `/home/kajianq-deploy/.ssh/authorized_keys` | `vps-deploy kajianq` + four verbs for `kajianq-api.service` + `systemctl restart kajianq-api.service`, `systemctl start kajianq-cron.service`, `nginx -t`, `certbot certificates` (the `systemctl restart` line goes at KajianQ's deploy switch; the cron start and the two diagnostics stay) |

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
# rumaq — bounded to rumaq-scraper-agent.service; the live timer is refused
sudo -n /usr/local/sbin/vps-deploy rumaq
sudo -n /usr/local/sbin/vps-deploy rumaq --rollback
sudo -n /usr/local/sbin/vps-deploy rumaq start
sudo -n /usr/local/sbin/vps-deploy rumaq stop
sudo -n /usr/local/sbin/vps-deploy rumaq restart
sudo -n /usr/local/sbin/vps-deploy rumaq status
# kajianq — bridge: deploy/rollback + four verbs; the legacy restart goes at the switch
sudo -n /usr/local/sbin/vps-deploy kajianq
sudo -n /usr/local/sbin/vps-deploy kajianq --rollback
sudo -n /usr/local/sbin/vps-deploy kajianq start
sudo -n /usr/local/sbin/vps-deploy kajianq stop
sudo -n /usr/local/sbin/vps-deploy kajianq restart
sudo -n /usr/local/sbin/vps-deploy kajianq status
# every deploy identity, for the shared doctor gate (read-only)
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

## Security boundary

Merge rights to this repository equal root on the box: the applier installs
whatever `main` says, including the sudoers grant and units. Review is the
load-bearing control; validation and rollback bound accidents, not malice.

Branch protection is a recorded decision, not an assumption: GitHub refuses
protection/rulesets for this private repository on the current plan
(`Upgrade to GitHub Pro`). The applier and `bin/bootstrap` probe it and refuse
to arm the timer unless it answers `enforced` or the operator passes
`--accept-unprotected` (recorded in `/var/lib/vps/protection`, repeated by
`--status`). Three ways forward: make the repository public (free protection,
public configuration); pay for GitHub Pro or an org plan; or accept that merge
rights equal root, with one writer and a rule never to push to `main`.
`CODEOWNERS` routes each directory and the deploy key is read-only.

**Residual risks, stated rather than hidden:**

- gunbatte runs as `kajianq-deploy` (its state dir is in that identity's home),
  so a compromised game process gets that account's unprivileged access, its
  `vps-deploy kajianq` grant and legacy commands. The systemd sandbox bounds it;
  moving gunbatte to its own service account is the revisit trigger.
- The homepage target is root-owned; only `vps-deploy` writes it ([DEPLOY](DEPLOY.md#current-boundaries)).
- `/srv/rumaq-scraper` is owned by `rumaq-scraper`; only `browsers/` is `rumaq-deploy`-owned, and the helper still owns the swap.

## What the box can never be asked to do

- Accept a deploy as `root` from a repository key, or run one repository's key as another app's deploy identity.
- Install a host file not declared in a `*/manifest` at the verified commit.
- Give a service account sudo, a login shell or a shared credential, or let one app read another app's env, state, database or deployed tree.
- Write `/etc` through `vps-deploy` (its path denylist refuses it), or widen an
  identity beyond its own `vps-deploy <app>`, four bounded verbs and the two
  diagnostics; a raw `systemctl` grant is a regression outside KajianQ's named legacy lines.
- A deploy identity can never read `/etc/*/*.env`, `/etc/vps/deploy.key` or
  `/etc/vps/deploy/*.conf` (the helper reads the contract and no verb takes a
  path argument), nor run an arbitrary sudo command, a root shell or
  `systemctl daemon-reload`, nor re-point `vps-deploy` at another app's config.
