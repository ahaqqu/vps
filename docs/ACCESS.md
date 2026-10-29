# ACCESS — every identity that can reach the box

One page, every principal: the human owner, the machine identities, the service
accounts, the keys each repository holds, the exact commands each may run, and
what each can never touch. It complements `docs/RESOURCES.md` (what exists) and
`docs/DEPLOY.md` (how a deploy moves) — when an incident starts with "who could
have done this?", this is the page.

The box is `v2202609422570524352` (`62.83.35.220`). The deploy identity is the
single shared account `kajianq-deploy`; service accounts never log in.

## At a glance

| Identity | Kind | Created / held by | Can log in? | Sudo? |
| --- | --- | --- | --- | --- |
| `ahaqqu` | human owner/admin | box install; SSH key + password | yes (the only human) | full, interactive |
| `root` applier key | machine credential | `/etc/vps/deploy.key`, read-only GitHub deploy key | only through `vps-apply.service` | n/a (root already) |
| `kajianq-deploy` | shared deploy identity | box bootstrap; one SSH key per repository | yes, key only, no password | only the exact commands below |
| `kajianq` | service account | KajianQ provisioning | no (`nologin`) | never |
| `rumaq-scraper` | service account | RumaQ provisioning | no (`nologin`) | never |
| `www-data` | packaged nginx worker | Debian nginx | no | never |

## The human owner — `ahaqqu`

The only identity that bootstraps, changes secrets, installs packages or edits
files by hand. It is also the break-glass path when the applier is broken.

**May run (examples, not a limit):**

```sh
ssh ahaqqu@62.83.35.220
sudo -i                                   # full root, interactive
sudo git -C /var/lib/vps/repo ...          # the applier checkout
sudo /usr/local/sbin/vps-apply [--status|--rollback]
sudo /usr/local/sbin/vps-deploy <app> [--rollback]   # same helper, no sudoers needed
sudo systemctl status|restart|enable ...   # any unit, deliberately
sudo certbot certificates
sudo -u postgres psql
```

**Can never be:** automated. The owner key and password are not in GitHub, not
in CI, and no workflow may assume them. `--bootstrap` is the only place a human
appears in a project's deploy path, and it is explicitly one-time.

## The root applier key — `/etc/vps/deploy.key`

A dedicated Ed25519 key with **read-only** access to `ahaqqu/vps` (a GitHub
deploy key, "Allow write access" unchecked). `vps-apply.service` runs
`/usr/local/sbin/vps-apply` as root on a timer; the wrapper fetches the
protected branch, checks the checkout is root-owned and byte-identical to
`origin/main`, and then the applier renders and installs the manifests.

**May do:** `git fetch` from GitHub as root; read the checkout; install the
files the manifests declare; restart/reload the services those files require.

**Can never do:** push (the key is read-only), merge, or apply a commit that is
not on the protected branch. A compromised box cannot rewrite the branch the
applier trusts.

## The shared deploy identity — `kajianq-deploy`

The one account every repository's CI authenticates as. It has no password and
no shell dotfiles of consequence; access is the public half of each
repository's deploy key appended to its `authorized_keys`.

| Repository | CI secret | Local keypair name (one per repo) | Host commands after phase 2 |
| --- | --- | --- | --- |
| [ahaqqu/KajianQ](https://github.com/ahaqqu/KajianQ) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/kajianq-deploy` | KajianQ is **not switched** in phase 2: its existing grant (`restart kajianq-api`, `start kajianq-cron`, read-only diagnostics, the legacy website rsync) is byte-identical and still live. |
| [ahaqqu/gunbatte](https://github.com/ahaqqu/gunbatte) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/gunbatte-deploy` | `sudo /usr/local/sbin/vps-deploy gunbatte`, `... --rollback`; read-only `nginx -t` / `certbot certificates` |
| [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/rumaq-vps-deploy` | `sudo /usr/local/sbin/vps-deploy rumaq`, `... --rollback`; read-only `nginx -t` / `certbot certificates` |
| [ahaqqu/homepage](https://github.com/ahaqqu/homepage) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/homepage` | `sudo /usr/local/sbin/vps-deploy homepage`, `... --rollback`; the site tree only, no unit and no `/etc`. |

Each repository's secret has the same name but a different keypair; revoking
one repository's key line in `~/.ssh/authorized_keys` revokes only that
repository. The grants are per app: a gunbatte deploy cannot run
`vps-deploy rumaq`.

The installed grant files are `/etc/sudoers.d/kajianq-deploy` (legacy, frozen
for phase 2), `/etc/sudoers.d/homepage-deploy`, `/etc/sudoers.d/gunbatte-deploy`
and `/etc/sudoers.d/rumaq-scraper-deploy`. Each names one app; none grants a
raw command.

**May run, exact commands (phase 2):**

```sh
# app deployment (the only privileged path)
sudo -n /usr/local/sbin/vps-deploy gunbatte
sudo -n /usr/local/sbin/vps-deploy gunbatte --rollback
sudo -n /usr/local/sbin/vps-deploy rumaq
sudo -n /usr/local/sbin/vps-deploy rumaq --rollback
sudo -n /usr/local/sbin/vps-deploy homepage
sudo -n /usr/local/sbin/vps-deploy homepage --rollback
sudo -n /usr/sbin/nginx -t                     # read-only
sudo -n /usr/bin/certbot certificates          # read-only

# unprivileged: upload the artifact, run the shared sweep
rsync -a app.tar.gz deploy@box:/srv/vps-incoming/<app>.tar.gz
bash /srv/vps-ops/doctor.sh
```

**Can never do:**

- run an arbitrary `sudo` command, a root shell, `daemon-reload`, or
  `systemctl` for a unit outside the app's own deploy contract;
- `rsync`/`cp`/`sed` into `/etc`, `/usr`, `/srv/vps-ops`, or another app's tree;
- read `/etc/*/env`, `/etc/*/proxy.env`, `/etc/vps/deploy.key` or
  `/etc/vps/deploy/*.conf` (all root-only; `vps-deploy` reads the config for
  it);
- deploy an app it has no grant for, pass a path to `vps-deploy`, or re-point
  the helper at another config (the app name is the only argument).

**Residual risk, stated rather than hidden:** gunbatte's server runs as
`kajianq-deploy` itself (its state dir lives in that identity's home), so a
compromised game process has the deploy identity's unprivileged access. The
systemd sandbox (`ProtectSystem=strict`, `ProtectHome=read-only`,
`ReadWritePaths=` its own dir, no new privileges) is what bounds it; a separate
service account is the revisit trigger. The root grant is still only the
`vps-deploy` command.

## Service accounts

### `kajianq` — the API

System user, no login, no sudo. `kajianq-api.service` runs Bun as this user.
It reads `/srv/kajianq` (read-only to the API) and reaches Postgres on
`127.0.0.1:5432` with the `kajianq` role. Its env is supplied by systemd from
`/etc/kajianq/api.env` (root-only), so the process sees the values but the file
stays unreadable.

**Can never:** sudo, read another app's env or tree, bind a public interface,
or reach Postgres as any role but `kajianq`.

### `rumaq-scraper` — the scraper

System user, no login, no sudo. Runs the nightly oneshot, the self-check and
the Scrape Now agent. Reads `/srv/rumaq-scraper` (deploy-owned, read-only to
it) and writes only `/var/lib/rumaq-scraper` (`ReadWritePaths`); outbound
network only. Its env is systemd-supplied from `/etc/rumaq-scraper/env`.

**Can never:** sudo, write the code tree, read another app's files, or touch
`/etc`.

### `www-data` — nginx

Packaged worker account. Reads `/srv/homepage`, `/srv/gunbatte/website`,
`/srv/kajianq/web` and the static sites; writes only its own logs. No shell, no
sudo. It never reads a tree inside a 0700 home.

## GitHub deploy keys and branch protection

- The applier key is **read-only** (`ahaqqu/vps` deploy key).
- Each app repository's CI key is a **write-less** SSH key for
  `kajianq-deploy`; it grants no GitHub API scope because it is not a GitHub
  App token.
- `main` in `ahaqqu/vps` is protected: merges only through a reviewed pull
  request. The applier refuses an unprotected branch unless the owner records
  `--accept-unprotected` at bootstrap (`/var/lib/vps/protection`); the status
  command prints that decision.
- The project repos are **not** granted write access to this repository; the
  applier's read-only key is the only path from GitHub to the box.

## What the box can never be asked to do

- Accept a deploy as `root` from a repository key.
- Install a host file that is not declared in a `*/manifest` at the verified
  commit.
- Have a service account with sudo, a login shell, or a shared credential.
- Have one app read another app's env, state, database or deployed tree.
- Write `/etc` through `vps-deploy`: the helper's config and targets live
  outside it, and its path denylist refuses `/etc`.
