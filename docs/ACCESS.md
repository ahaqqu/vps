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
phase 2.

## At a glance

| Identity | Kind | Created / held by | Can log in? | Sudo? |
| --- | --- | --- | --- | --- |
| `ahaqqu` | human owner/admin | box install; SSH key + password | yes (the only human) | full, interactive |
| `root` applier key | machine credential | `/etc/vps/deploy.key`, read-only GitHub deploy key | only through `vps-apply.service` | n/a (root already) |
| `homepage-deploy` | deploy identity | `bin/bootstrap` (`vps/identities`) + homepage's key | yes, key only, no password | only `vps-deploy homepage`, its rollback, and the two read-only doctor diagnostics |
| `gunbatte-deploy` | deploy identity | `bin/bootstrap` + gunbatte's key | yes, key only, no password | only `vps-deploy gunbatte`, its rollback, and the diagnostics |
| `rumaq-deploy` | deploy identity | `bin/bootstrap` + RumaQ's key | yes, key only, no password | only `vps-deploy rumaq`, its rollback, and the diagnostics |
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
| [ahaqqu/homepage](https://github.com/ahaqqu/homepage) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/homepage` | `homepage-deploy` | `/home/homepage-deploy/.ssh/authorized_keys` | `vps-deploy homepage` + rollback + diagnostics |
| [ahaqqu/gunbatte](https://github.com/ahaqqu/gunbatte) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/gunbatte-deploy` | `gunbatte-deploy` | `/home/gunbatte-deploy/.ssh/authorized_keys` | `vps-deploy gunbatte` + rollback + diagnostics |
| [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ) | `VPS_DEPLOY_SSH_KEY` | `~/.ssh/rumaq-vps-deploy` | `rumaq-deploy` | `/home/rumaq-deploy/.ssh/authorized_keys` | `vps-deploy rumaq` + rollback + diagnostics |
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

Before the first apply the box carries a fifth fragment, RumaQ's
`/etc/sudoers.d/rumaq-scraper-deploy`, written by RumaQ's old installer. It
grants the shared `kajianq-deploy` account six commands: start the nightly job
blocking and `--no-block`, reset its failed state, restart the Scrape Now agent,
and run the root ingest-url helper. `rumaq/manifest` declares a `retire|` row
for that exact file: the first apply deletes it only while its bytes still hash
to the pinned sha256, journals it for rollback, and re-runs `visudo -cf` on the
installed sudoers tree. A hash mismatch aborts the apply before anything is
written. **After the first apply the installed grant files are four** —
`/etc/sudoers.d/kajianq-deploy` (legacy, frozen for phase 2),
`/etc/sudoers.d/homepage-deploy`, `/etc/sudoers.d/gunbatte-deploy` and
`/etc/sudoers.d/rumaq-deploy` — and each names one account and one app.

**May run, exact commands (phase 2):**

```sh
# homepage
sudo -n /usr/local/sbin/vps-deploy homepage
sudo -n /usr/local/sbin/vps-deploy homepage --rollback
# gunbatte
sudo -n /usr/local/sbin/vps-deploy gunbatte
sudo -n /usr/local/sbin/vps-deploy gunbatte --rollback
# rumaq
sudo -n /usr/local/sbin/vps-deploy rumaq
sudo -n /usr/local/sbin/vps-deploy rumaq --rollback
# every deploy identity, for the shared doctor gate (read-only)
sudo -n /usr/sbin/nginx -t
sudo -n /usr/bin/certbot certificates

# unprivileged: upload the artifact, run the shared sweep
rsync -a app.tar.gz <identity>@box:/srv/vps-incoming/<app>.tar.gz
bash /srv/vps-ops/doctor.sh
```

**Can never do:**

- run an arbitrary `sudo` command, a root shell, `daemon-reload`, or
  `systemctl` for a unit outside the app's own deploy contract (the helper
  starts only the contract's declared units and health unit);
- `rsync`/`cp`/`sed` into `/etc`, `/usr`, `/srv/vps-ops`, or another app's tree;
- read `/etc/*/env`, `/etc/*/proxy.env`, `/etc/vps/deploy.key` or
  `/etc/vps/deploy/*.conf` (all root-only; `vps-deploy` reads the config for
  it);
- deploy an app it has no grant for, pass a path to `vps-deploy`, or re-point
  the helper at another config (the app name is the only argument).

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
network only. Its env is systemd-supplied from `/etc/rumaq-scraper/env`.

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
