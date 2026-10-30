# ACCESS — every identity that can reach the box

One page, every principal: the human owner, the machine identities, the service
accounts, the keys each repository holds, the exact commands each may run, and
what each can never touch. It complements `docs/RESOURCES.md` (what exists) and
`docs/DEPLOY.md` (how a deploy moves) — when an incident starts with "who could
have done this?", this is the page.

The box is `v2202609422570524352` (`62.83.35.220`). Every app repository has its
**own** deploy identity: no two repositories share a login account for
`vps-deploy`, so a key can run only its own app. The one shared account,
`kajianq-deploy`, is the frozen KajianQ deploy identity (phase 3) *and* the
service user `gunbatte.service` runs as; it gains no new `vps-deploy` grant in
phase 2. Ingress and host configuration remain PR-only through this repository
and the root applier: a deploy identity can operate its own declared services,
but it cannot edit a site, a unit, a timer, a sudoers file or `/etc`.

## At a glance

| Identity | Kind | Created / held by | Can log in? | Sudo? |
| --- | --- | --- | --- | --- |
| `ahaqqu` | human owner/admin | box install; SSH key + password | yes (the only human) | full, interactive |
| `root` applier key | machine credential | `/etc/vps/deploy.key`, read-only GitHub deploy key | only through `vps-apply.service` | n/a (root already) |
| `homepage-deploy` | deploy identity | `bin/bootstrap` (`vps/identities`) + homepage's key | yes, key only, no password | only `vps-deploy homepage` (deploy, rollback and four service verbs that refuse because the static contract declares no units), and the two read-only doctor diagnostics |
| `gunbatte-deploy` | deploy identity | `bin/bootstrap` + gunbatte's key | yes, key only, no password | only `vps-deploy gunbatte` (deploy, rollback and four bounded service verbs for `gunbatte.service`), and the diagnostics |
| `rumaq-deploy` | deploy identity | `bin/bootstrap` + RumaQ's key | yes, key only, no password | only `vps-deploy rumaq` (deploy, rollback and four bounded service verbs for `rumaq-scraper-agent.service`, never the live timer), and the diagnostics |
| `kajianq-deploy` | frozen KajianQ deploy identity; also gunbatte's service user | box bootstrap; KajianQ's key | yes, key only, no password | only KajianQ's legacy commands (below); **no `vps-deploy`** until phase 3 |
| `kajianq` | service account | KajianQ provisioning | no (`nologin`) | never |
| `rumaq-scraper` | service account | RumaQ provisioning | no (`nologin`) | never |
| `www-data` | packaged nginx worker | Debian nginx | no | never |

All four deploy identities are members of the `vps-upload` group, which owns
`/srv/vps-incoming` (2775). Membership is upload-only: the helper refuses an
artifact whose owner is not the contract's `upload_user`, so one identity
cannot deploy another app even by overwriting its upload file.

## The human owner — `ahaqqu`

The only identity that bootstraps, changes secrets, installs packages or edits
files by hand. It is also the break-glass path when the applier is broken.

**May run (examples, not a limit):**

```sh
ssh ahaqqu@62.83.35.220
sudo -i                                   # full root, interactive
sudo git -C /var/lib/vps/repo ...          # the applier checkout
sudo /usr/local/sbin/vps-apply [--status|--rollback]
sudo /usr/local/sbin/vps-deploy <app> [--rollback|start|stop|restart|status]   # same helper, no sudoers needed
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

## Deploy identities — one account per repository

`bin/bootstrap` reads `vps/identities`, creates each account with an empty
`~/.ssh/authorized_keys`, and adds it to `vps-upload`. The applier installs each
app's sudoers fragment (`*/sudoers/<identity>`) after `visudo -cf` accepts it.
A repository's key is not appended at bootstrap: it is appended in the same
session that switches that repository to `vps-deploy`, in this order —

1. append the repository's public key to its own account's `authorized_keys`;
2. switch the repository's CI deploy to that account and `vps-deploy <app>`,
   and prove one deploy through it;
3. remove the repository's old line from `kajianq-deploy`.

Between steps 1 and 3 the same key is in two accounts. That is the cutover
window, and it lasts only while the old command is still the only working one;
no repository key may sit in two accounts outside it, and no account carries
two repositories' `vps-deploy` grants. The per-project commands and the
fingerprint check are in `runbook/BOOTSTRAP.md` § 8a. Until a repository
switches, its existing key line stays on `kajianq-deploy`; the new identity's
grant exists but that key cannot use it.

| Repository | CI secret | Local private key | Box account | `authorized_keys` on the box | Phase-2 grant |
| --- | --- | --- | --- | --- | --- |
| [ahaqqu/homepage](https://github.com/ahaqqu/homepage) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/homepage` | `homepage-deploy` | `/home/homepage-deploy/.ssh/authorized_keys` | `vps-deploy homepage` deploy/rollback + four service verbs (all refuse: the static contract has no units) + diagnostics |
| [ahaqqu/gunbatte](https://github.com/ahaqqu/gunbatte) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/gunbatte-deploy` | `gunbatte-deploy` | `/home/gunbatte-deploy/.ssh/authorized_keys` | `vps-deploy gunbatte` deploy/rollback + four service verbs for `gunbatte.service` + diagnostics |
| [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/rumaq-vps-deploy` | `rumaq-deploy` | `/home/rumaq-deploy/.ssh/authorized_keys` | `vps-deploy rumaq` deploy/rollback + four service verbs for `rumaq-scraper-agent.service` (never `rumaq-scraper.timer`) + diagnostics |
| [ahaqqu/KajianQ](https://github.com/ahaqqu/KajianQ) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/kajianq-deploy` | `kajianq-deploy` | `/home/kajianq-deploy/.ssh/authorized_keys` | KajianQ's **legacy** grant is byte-identical in phase 2 and has four commands: `systemctl restart kajianq-api.service`, `systemctl start kajianq-cron.service`, `nginx -t` and `certbot certificates`. Both rsyncs are unprivileged and not granted. It has **no** `vps-deploy` grant; that arrives with the phase-3 switch. |

The homepage repository deploys through `vps-deploy` as `homepage-deploy`.
The owner's switch: append the homepage repository's public key
to `/home/homepage-deploy/.ssh/authorized_keys`, then point its CI at
`homepage-deploy` (the repository's variable, or the workflow default) and
prove one deploy; only then remove the retired homepage line from
`/home/kajianq-deploy/.ssh/authorized_keys` (the order is in
`runbook/BOOTSTRAP.md` § 8a). The first apply also converges `/srv/homepage`
from its legacy `ahaqqu:kajianq-deploy 2775` posture to `root:root 0755`, so
the legacy homepage rsync as `kajianq-deploy` fails closed at the filesystem:
no group write, no setgid, and no helper involved. Gunbatte's and RumaQ's
current deploys still authenticate as `kajianq-deploy`; their new identities'
grants fail closed until each project changes to `vps-deploy`.

RumaQ's old fifth fragment, `/etc/sudoers.d/rumaq-scraper-deploy`, was written
by RumaQ's old installer. It granted the shared `kajianq-deploy` account six
commands: start the nightly job blocking and `--no-block`, reset its failed
state, restart the Scrape Now agent, and run the root ingest-url helper.
`rumaq/manifest` declares a `retire|` row for that exact file: the applier
deleted it only while its bytes still hashed to the pinned sha256, journaled it
for rollback, and re-ran `visudo -cf` on the installed sudoers tree. A hash
mismatch aborts the apply before anything is written, and the row stays as a
standing guard. The consolidated env change retires the helper itself and the
separate `render.env` it read in the same way; the single
`/etc/rumaq/scraper.env` now owns `RUMAQ_INGEST_URL`, so no helper can rewrite
the root-only file. **After the first apply the installed grant files are four**
— `/etc/sudoers.d/kajianq-deploy` (legacy, frozen for phase 2),
`/etc/sudoers.d/homepage-deploy`, `/etc/sudoers.d/gunbatte-deploy` and
`/etc/sudoers.d/rumaq-deploy` — and each names one account and one app.

RumaQ's env cutover is a one-time owner action: the live secrets file is moved
to `/etc/rumaq/scraper.env` as root immediately before that apply, mode 0600,
and `RUMAQ_INGEST_URL` / `RUMAQ_PUBLISH=true` are kept unchanged. The applier
never installs or rewrites an env file, so the move is the only writer of the
new path until the owner edits it. The runbook keeps a bridge symlink at the
old path while the old units still read it, through a failed pass and through
rollback, and removes it only after the new units are verified.

**May run, exact commands (phase 2):**

```sh
# homepage — deploy/rollback; the static contract declares no units, so every
# service verb refuses without running systemctl
sudo -n /usr/local/sbin/vps-deploy homepage
sudo -n /usr/local/sbin/vps-deploy homepage --rollback
sudo -n /usr/local/sbin/vps-deploy homepage start
sudo -n /usr/local/sbin/vps-deploy homepage stop
sudo -n /usr/local/sbin/vps-deploy homepage restart
sudo -n /usr/local/sbin/vps-deploy homepage status
# gunbatte — the service verbs are bounded to gunbatte.service
sudo -n /usr/local/sbin/vps-deploy gunbatte
sudo -n /usr/local/sbin/vps-deploy gunbatte --rollback
sudo -n /usr/local/sbin/vps-deploy gunbatte start
sudo -n /usr/local/sbin/vps-deploy gunbatte stop
sudo -n /usr/local/sbin/vps-deploy gunbatte restart
sudo -n /usr/local/sbin/vps-deploy gunbatte status
# rumaq — the service verbs are bounded to rumaq-scraper-agent.service; the
# live rumaq-scraper.timer is refused
sudo -n /usr/local/sbin/vps-deploy rumaq
sudo -n /usr/local/sbin/vps-deploy rumaq --rollback
sudo -n /usr/local/sbin/vps-deploy rumaq start
sudo -n /usr/local/sbin/vps-deploy rumaq stop
sudo -n /usr/local/sbin/vps-deploy rumaq restart
sudo -n /usr/local/sbin/vps-deploy rumaq status
# every deploy identity, for the shared doctor gate (read-only)
sudo -n /usr/sbin/nginx -t
sudo -n /usr/bin/certbot certificates

# unprivileged: upload the artifact, run the shared sweep
rsync -a app.tar.gz <identity>@box:/srv/vps-incoming/<app>.tar.gz
bash /srv/vps-ops/doctor.sh
```

The service verbs are bounded to the `.service` units named in the app's
root-installed `/etc/vps/deploy/<app>.conf`. `start` and `restart` call
`systemctl` directly; for a `kind=service` contract they then wait through at
most ten one-second checks for the unit to become active, while a
`kind=oneshot` contract succeeds when `systemctl` returns 0 because its unit
legitimately ends inactive after it completes. `stop` calls `systemctl stop`;
`status` queries `systemctl is-active` and
`systemctl show -p ActiveState,SubState`, prints
`<unit>: <state> (<substate>)`, and exits 0 when the query succeeded even if
the unit is inactive. The helper refuses an app whose contract declares no
units (homepage) and refuses every `.timer`, so the live `rumaq-scraper.timer`
cannot be started, stopped, restarted or queried through these grants. No verb
passes a caller-supplied unit name or runs through a shell.

Ingress and configuration changes are still **PR-only**: a site, unit, timer,
sudoers fragment, env template or deploy contract is changed in this repository,
reviewed and installed by the root applier. The service verbs never edit a unit,
reload systemd or write `/etc`.

**Can never do:**

- run an arbitrary `sudo` command, a root shell, `daemon-reload`, or
  `systemctl` for a unit outside the app's own deploy contract (the helper
  starts only the contract's declared units and health unit, and its service
  verbs act only on the contract's `.service` units);
- control a timer (the live `rumaq-scraper.timer` is refused), an undeclared
  unit, or another app's units; an app whose contract declares no units
  (homepage) refuses every service verb;
- change ingress or host configuration — a site, unit, timer, sudoers fragment,
  env template or deploy contract is PR-only through this repository and the
  root applier;
- `rsync`/`cp`/`sed` into `/etc`, `/usr`, `/srv/vps-ops`, or another app's tree;
- read `/etc/*/*.env`, `/etc/*/proxy.env`, `/etc/vps/deploy.key` or
  `/etc/vps/deploy/*.conf` (all root-only; `vps-deploy` reads the config for
  it);
- deploy an app it has no grant for, pass a path to `vps-deploy`, or re-point
  the helper at another config (the app name and, for a service verb, the verb
  are the only arguments).

**Residual risks, stated rather than hidden:**

- gunbatte's server runs as `kajianq-deploy` itself (its state dir lives in that
  identity's home), so a compromised game process has `kajianq-deploy`'s
  unprivileged access and — because that account is the frozen KajianQ deploy
  identity — could run KajianQ's legacy **sudo** commands. It still cannot run
  any `vps-deploy`. The systemd sandbox (`ProtectSystem=strict`,
  `ProtectHome=read-only`, `ReadWritePaths=` its own dir, no new privileges)
  bounds the process; moving gunbatte to its own service account is the revisit
  trigger.
- `/srv/homepage` is `root:root 0755` after the first apply, so no deploy
  identity owns the target directory and the retired homepage rsync as
  `kajianq-deploy` cannot create, replace or remove entries. The applier's
  `dir` row is metadata-converging, not create-only: the first apply compares
  the existing path with `root:root 0755` and runs `chown`/`chmod` when either
  differs; the mode is applied exactly, so the legacy setgid bit does not
  survive (the applier journal records the old mode). Files already inside keep
  their previous owners until the first helper deploy, which replaces every
  entry root-owned — run `vps-deploy homepage` promptly after the key switch.
  From that swap on, `vps-deploy` is the only writer; nginx reads the tree
  world-readable.
- `/srv/rumaq-scraper` is owned by the service user `rumaq-scraper` so the code
  tree cannot be rewritten directly by the deploy identity; only the
  `browsers/` cache is `rumaq-deploy`-owned. The helper still owns the swap.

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
the Scrape Now agent. Owns `/srv/rumaq-scraper`, reads `/srv/rumaq-scraper` as
itself, and writes only `/var/lib/rumaq-scraper` (`ReadWritePaths`); outbound
network only. Its env is systemd-supplied from `/etc/rumaq/scraper.env`, the
single root-only file that also holds `RUMAQ_INGEST_URL`.

**Can never:** sudo, write another app's files, or touch `/etc`.

### `www-data` — nginx

Packaged worker account. Reads `/srv/homepage`, `/srv/gunbatte/website`,
`/srv/kajianq/web` and the static sites; writes only its own logs. No shell, no
sudo. It never reads a tree inside a 0700 home.

## GitHub deploy keys and branch protection

- The applier key is **read-only** (`ahaqqu/vps` deploy key).
- Each app repository's CI key is a **write-less** SSH key for its own deploy
  identity; it grants no GitHub API scope because it is not a GitHub App token.
- `main` in `ahaqqu/vps` is protected: merges only through a reviewed pull
  request. The applier refuses an unprotected branch unless the owner records
  `--accept-unprotected` at bootstrap (`/var/lib/vps/protection`); the status
  command prints that decision.
- The project repos are **not** granted write access to this repository; the
  applier's read-only key is the only path from GitHub to the box.

## What the box can never be asked to do

- Accept a deploy as `root` from a repository key.
- Run one repository's key as another app's deploy identity.
- Install a host file that is not declared in a `*/manifest` at the verified
  commit.
- Have a service account with sudo, a login shell, or a shared credential.
- Have one app read another app's env, state, database or deployed tree.
- Write `/etc` through `vps-deploy`: the helper's config and targets live
  outside it, and its path denylist refuses `/etc`.
