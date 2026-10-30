# Bootstrap runbook — install the applier, once

Follow this literally, as root, on the box. It is the only time you need `sudo`
for configuration: after step 6 the timer owns the files this repository
declares, and a merged pull request is the deploy.

Time: about 25 minutes. What it does **not** do: create the project service
accounts, fill secrets, append the repository deploy keys, issue certificates,
or switch the project deploy scripts. It **does** create the four per-app deploy
identities from `vps/identities` and their `authorized_keys` files; the public
key lines are the owner's separate step in § 3c. Everything else is listed in
§ 3b and `docs/DEPLOY.md` § Deferred.

## 0. Prerequisites (check before starting)

- The box is Debian with nginx, systemd and Postgres already serving KajianQ.
  This repository installs the same KajianQ files `provision/vps/apply.sh`
  installs, so the first pass is a **no-op** for KajianQ. It additionally
  creates the homepage/gunbatte/rumaq host artifacts this phase migrated.
- `git`, `shellcheck`, `logrotate`, `nginx`, `systemd-analyze`, `visudo`,
  `rsync` and `curl` are installed (`shellcheck` is the only optional one: the
  applier warns and CI covers the full lint).
- Branch protection on `main` must be enabled **before** anyone else gets write
  access. Verify from your workstation:

  ```sh
  gh api repos/ahaqqu/vps/branches/main/protection >/dev/null && echo protected
  ```

  If that fails with an upgrade message, protection is not available on this
  repository's current plan (private repository). Choose one of:
  1. make the repository public (free protection; the configuration becomes
     public);
  2. upgrade to GitHub Pro (protection, repository stays private);
  3. accept the gap: one writer — you — and the rule is never to push to `main`
     directly, always merge a reviewed pull request.

  Option 3 is explicit, not a default: `bin/bootstrap` refuses to arm the timer
  without protection unless you pass `--accept-unprotected`, which prints what
  you are accepting and records it in `/var/lib/vps/protection`. `vps-apply
  --status` then prints `branch protection: accepted-unprotected` and `NO
  enforced review`. `README.md` § Security boundary states the same.

## 1. Create the read-only deploy key (as root, on the box)

```sh
sudo install -d -o root -g root -m 0700 /etc/vps
sudo ssh-keygen -t ed25519 -N '' -C 'vps-applier (read-only)' -f /etc/vps/deploy.key
sudo cat /etc/vps/deploy.key.pub
```

Add the printed key to GitHub: repository **Settings → Deploy keys → Add deploy
key**, paste, and **leave "Allow write access" unchecked**. The applier only
fetches; a write-enabled key would let a compromised box rewrite the branch the
applier trusts.

## 2. Pin the forge's host key

The applier refuses to trust-on-first-use a host key while running as root, so
`/var/lib/vps/known_hosts` must exist and be correct.

```sh
sudo install -d -o root -g root -m 0755 /var/lib/vps
ssh-keyscan -t ed25519 github.com | sudo tee /var/lib/vps/known_hosts >/dev/null
sudo chmod 0644 /var/lib/vps/known_hosts
ssh-keygen -lf /var/lib/vps/known_hosts
```

Compare the fingerprint with GitHub's published Ed25519 fingerprint
(`SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU` at the time of writing;
re-check <https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints>).
If it does not match, stop — do not continue with a host key you did not verify.

## 3. Clone to the canonical path

The installed wrapper and the unit name one path, so this is not configurable:

```sh
sudo GIT_SSH_COMMAND='ssh -i /etc/vps/deploy.key -o IdentitiesOnly=yes \
  -o UserKnownHostsFile=/var/lib/vps/known_hosts -o StrictHostKeyChecking=yes' \
  git clone git@github.com:ahaqqu/vps.git /var/lib/vps/repo
sudo git -C /var/lib/vps/repo status --short   # must print nothing
sudo git -C /var/lib/vps/repo log --oneline -1
sudo find /var/lib/vps/repo -xdev \( ! -user root -o -perm /022 \) -print
# expect: no output. The wrapper runs repo code as root, so it refuses a
# checkout any other account can write; fix with:
#   sudo chown -R root:root /var/lib/vps/repo && sudo chmod -R go-w /var/lib/vps/repo
```

This step is load-bearing: the checkout holds the code root executes. The
installed `/usr/local/sbin/vps-apply` (step 5) is the guarded root entry point —
it repeats the ownership check before it execs anything from the checkout, and
the applier re-checks the whole tree. Run the applier by hand through the
wrapper, never `/var/lib/vps/repo/bin/apply`. `bin/bootstrap` is the one-time
exception: it runs before the wrapper exists, which is why the `find` above
must print nothing.

## 3b. The owner's one-time host setup (before the first apply)

These are the actions no manifest can express (see `docs/DEPLOY.md` § Not
expressible as a file). Do them in this order; the first apply refuses to
render a project whose env file is missing or loose.

```sh
cd /var/lib/vps/repo

# 1. the one service account this phase needs and the box does not have yet
id -u rumaq-scraper >/dev/null 2>&1 ||
  sudo useradd --system --home-dir /var/lib/rumaq-scraper \
    --shell /usr/sbin/nologin rumaq-scraper

# 2. root-only env files. CREATE ONLY WHEN ABSENT: /etc/rumaq-scraper/env on
#    the live box already holds the production keys and RUMAQ_PUBLISH, and the
#    nightly timer is live. Overwriting it would break production.
sudo install -d -o root -g root -m 0750 /etc/homepage /etc/gunbatte /etc/rumaq-scraper
[ -f /etc/homepage/proxy.env ]  || sudo install -o root -g root -m 0600 homepage/env/proxy.env.example  /etc/homepage/proxy.env
[ -f /etc/gunbatte/proxy.env ]  || sudo install -o root -g root -m 0600 gunbatte/env/proxy.env.example  /etc/gunbatte/proxy.env
[ -f /etc/rumaq-scraper/env ]   || sudo install -o root -g root -m 0600 rumaq/env/scraper.env.example   /etc/rumaq-scraper/env
[ -f /etc/rumaq-scraper/render.env ] || sudo install -o root -g root -m 0600 rumaq/env/render.env.example /etc/rumaq-scraper/render.env
# Fill only the placeholders in files the step above created; leave every
# existing value (especially RUMAQ_PUBLISH=true) alone.
sudoedit /etc/homepage/proxy.env /etc/gunbatte/proxy.env \
         /etc/rumaq-scraper/env /etc/rumaq-scraper/render.env
# Every file is 0600 root:root; the applier refuses a group/other-readable
# env file, a missing render variable, or a value still containing CHANGE_ME.

# 3. retire the packaged logrotate stanzas (rename, never delete: dpkg must
#    not prompt on a future nginx/postgresql upgrade)
sudo mv /etc/logrotate.d/nginx /etc/logrotate.d/nginx.disabled
sudo mv /etc/logrotate.d/postgresql-common /etc/logrotate.d/postgresql-common.disabled
```

Do **not** disable or enable `rumaq-scraper.timer`. It is live production: it
is enabled and active today, it spends Gemini quota every night, and the apply
must preserve that. Record its next elapse before the first apply so § 6 can
prove nothing moved:

```sh
systemctl is-enabled rumaq-scraper.timer     # expected: enabled
systemctl is-active rumaq-scraper.timer      # expected: active
systemctl list-timers rumaq-scraper.timer --no-pager   # record NEXT
```

# 4. record the live bytes the apply is about to replace, and check the site
#    links. Do this BEFORE the first apply: gunbatte.service is a `config` row,
#    so the apply rewrites it, and a `link` row refuses to replace a regular
#    `sites-enabled` file (gunbatte's live entry is one).
sudo install -d -o root -g root -m 0700 /root/phase2-pre
sudo cp -a /etc/systemd/system/gunbatte.service /root/phase2-pre/gunbatte.service
sudo cp -a /etc/nginx/sites-available/gunbatte.conf /root/phase2-pre/gunbatte.conf
sudo cp -a /etc/nginx/sites-available/homepage.conf /root/phase2-pre/homepage.conf
sudo sha256sum /root/phase2-pre/*
# Compare with the table in § 6a. A mismatch means the box drifted since this
# runbook was written: stop, report both hashes, and do not apply yet.

ls -l /etc/nginx/sites-enabled/homepage.conf /etc/nginx/sites-enabled/gunbatte.conf
# expected: -> /etc/nginx/sites-available/<name>.conf
sudo cmp /etc/nginx/sites-available/gunbatte.conf /etc/nginx/sites-enabled/gunbatte.conf
# If an entry is a regular file and cmp says the files are identical, move the
# enabled copy aside so the applier can create its link:
#   sudo mv /etc/nginx/sites-enabled/gunbatte.conf /root/phase2-pre/gunbatte-enabled.conf
# If they differ, reconcile first: copy the reviewed live file into
# sites-available (the `once` row then matches live TLS), run `sudo nginx -t`,
# and only then move the enabled copy aside and apply. Never let the applier
# link a sites-available file that does not carry the live TLS blocks.

## 3c. Append each repository's deploy public key

After `bin/bootstrap` has created the identities and their
`authorized_keys` files, append each repository's **public** key line to the
matching account. This is the only step that makes a repository key map to its
identity; the mapping and the private-key path per repository are in
`docs/ACCESS.md`.

```sh
# as ahaqqu, with each repository's existing public key on the workstation
# homepage  -> /home/homepage-deploy/.ssh/authorized_keys
# gunbatte  -> /home/gunbatte-deploy/.ssh/authorized_keys
# RumaQ     -> /home/rumaq-deploy/.ssh/authorized_keys
# KajianQ   -> /home/kajianq-deploy/.ssh/authorized_keys   (frozen phase-2 account)
sudo -u homepage-deploy tee -a /home/homepage-deploy/.ssh/authorized_keys < homepage.pub
sudo -u gunbatte-deploy tee -a /home/gunbatte-deploy/.ssh/authorized_keys < gunbatte.pub
sudo -u rumaq-deploy    tee -a /home/rumaq-deploy/.ssh/authorized_keys    < rumaq.pub
# Never put two repositories' keys in one identity: that is the shared-account
# bug A1 closed. Check with:
sudo grep -c . /home/*-deploy/.ssh/authorized_keys
```

## 4. Confirm the root-only env files

```sh
sudo stat -c '%U:%G %a %n' \
  /etc/kajianq/proxy.env /etc/homepage/proxy.env /etc/gunbatte/proxy.env \
  /etc/rumaq-scraper/env /etc/rumaq-scraper/render.env
# expect: root:root 600 for every line
sudo grep -c '^KAJIANQ_' /etc/kajianq/proxy.env   # expect 4
id rumaq-scraper                                  # the service account exists
id homepage-deploy gunbatte-deploy rumaq-deploy   # bootstrap created them
```

`/etc/kajianq/proxy.env` must define `KAJIANQ_DOMAIN`, `KAJIANQ_TLS_CERT`,
`KAJIANQ_TLS_KEY` and `KAJIANQ_API_UPSTREAM`; the homepage/gunbatte/rumaq files
must define every `requires` variable in their manifests. The applier refuses a
file that is missing, not root-owned, readable by group/other, or still carrying
`CHANGE_ME`. `api.env` and `backup.env` are the application's files and are not
read by the applier; `render.env` is read only by the root repair helper.

## 5. Bootstrap

Preview first, then run it. Add `--accept-unprotected` only if step 0 chose
option 3:

```sh
sudo /var/lib/vps/repo/bin/bootstrap --dry-run
sudo /var/lib/vps/repo/bin/bootstrap
```

What it does, in order: probes branch protection and records the decision (or
refuses with the three options); verifies the checkout is the protected branch,
root-owned, clean and equal to `origin/main`; installs `/usr/local/sbin/vps-apply`
and the applier unit; runs the **first apply through systemd** (so the unit, its
protections and its environment are proven, not just the script); verifies the
result. The vps manifest's `enable_now` row enables the timer on that first
apply, and bootstrap confirms it. The timer is never armed before the first
apply succeeds.

On a box that already runs KajianQ's `provision/vps/apply.sh` files, the
KajianQ rows are byte-identical and stay untouched, but this **is not a no-op
pass**: the phase-2 set creates the homepage/gunbatte/rumaq sites, units,
grants, deploy contracts, the shared doctor, the log rotation and the shared
`vps/` directories it did not own before. Expect `vps: applied <commit>` and a
transaction, not `vps: no changes to apply`. The **second** `vps-apply` is the
no-op pass (`last_pass`) that proves convergence; run it before accepting § 6.

## 6. Verify

```sh
systemctl status vps-apply.timer --no-pager          # active (waiting)
systemctl list-timers vps-apply.timer --no-pager
sudo /usr/local/sbin/vps-apply --status              # applied <commit>
sudo /usr/local/sbin/vps-apply                       # second pass: last_pass, no changes
systemctl is-enabled kajianq-api.service kajianq-cron.timer kajianq-backup.timer
systemctl is-enabled gunbatte.service rumaq-scraper-agent.service
systemctl is-enabled rumaq-scraper.timer             # expected: enabled
systemctl is-active rumaq-scraper.timer              # expected: active (waiting)
systemctl list-timers rumaq-scraper.timer --no-pager # NEXT unchanged from § 3b
sudo nginx -t
bash /srv/vps-ops/doctor.sh
sudo journalctl -u vps-apply.service -n 40 --no-pager
sudo journalctl -t vps-deploy -n 20 --no-pager
```

### 6a. What the apply changed, and the deliberate gunbatte restart

The phase-2 templates are reconstructed for gunbatte and migrated for homepage,
and the first apply rewrites `gunbatte.service`. § 3b recorded the live bytes in
`/root/phase2-pre/` and verified them against these hashes:

| File | Live SHA-256 at preparation |
| --- | --- |
| `/etc/systemd/system/gunbatte.service` | `7661bf5fbd7d4e8586005ff9c680b3503cb007d766f3c2c7f4b454d94b9130c0` |
| `/etc/nginx/sites-available/gunbatte.conf` | `41f4b7e831316d8a4de719a2dba8728ada9f3d788d0259fa9d26a1d12d1cce62` |
| `/etc/nginx/sites-available/homepage.conf` | `9e908ff34f83d090810847bf84fb9255dbaf03b013be6a53f438a0384a12ac23` |

After the apply, compare the installed bytes with that record. The diff is the
exact change this transaction made; it is not assumed benign:

```sh
sudo diff -u /root/phase2-pre/gunbatte.service /etc/systemd/system/gunbatte.service
sudo diff -u /root/phase2-pre/gunbatte.conf /etc/nginx/sites-available/gunbatte.conf
sudo diff -u /root/phase2-pre/homepage.conf /etc/nginx/sites-available/homepage.conf
```

Read the diff before restarting gunbatte. A changed `ExecStart`, sandbox
directive, environment file or port is a live-behaviour change; if the diff is
not what this PR described, stop and roll the transaction back:

```sh
sudo /usr/local/sbin/vps-apply --rollback
```

If the diff is understood and accepted, prove the new unit deliberately rather
than discovering it on the next deploy:

```sh
sudo systemctl daemon-reload
sudo systemctl restart gunbatte.service
systemctl is-active gunbatte.service
journalctl -u gunbatte.service -n 40 --no-pager
curl -fsS http://127.0.0.1:8321/ladder >/dev/null && echo gunbatte-healthy
```

If gunbatte does not come back, restore the recorded unit and restart it, then
report:

```sh
sudo install -o root -g root -m 0644 /root/phase2-pre/gunbatte.service \
  /etc/systemd/system/gunbatte.service
sudo systemctl daemon-reload
sudo systemctl restart gunbatte.service
```

Accept the bootstrap only when:

- `vps-apply.timer` is active and `vps-apply.service`'s last run is `successful`;
- the applied commit matches `git -C /var/lib/vps/repo rev-parse HEAD`, and the
  second pass reports `last_pass` with no changes;
- `nginx -t` is green and the API answers its health check;
- `/usr/local/sbin/vps-deploy` and its
  `/usr/local/lib/vps-deploy-config.sh` grammar exist and are root-owned;
- `/srv/vps-ops/doctor.sh` exists and runs (phase 2: `kajianq-deploy`-owned in
  the 2775 directory; the phase-3 cutover flips both to root:root — see
  `docs/DEPLOY.md` § `/srv/vps-ops`);
- `/etc/vps/deploy/{homepage,gunbatte,rumaq}.conf` are root:root 0600;
- `/etc/sudoers.d/{homepage,gunbatte,rumaq}-deploy` each name only their own
  identity and app (the per-app grants), and `kajianq-deploy` gained no
  `vps-deploy` line;
- the rumaq timer is still `enabled` + `active (waiting)` and its next elapse is
  unchanged;
- the applier's journal contains no `ERROR`.

## 7. Rollback drill

The applier is only proven when it has restored real bytes. Do **not** roll
back the phase-2 first apply: it installed the applier and the timer that the
rollback would remove beneath you. Prove the state now, then run the drill on
the first **subsequent** merged change (for example a logrotate stanza edit):

```sh
sudo /usr/local/sbin/vps-apply --status   # names the phase-2 transaction
```

**On the first change after bootstrap** (any merged change to this repository):

```sh
sudo systemctl stop vps-apply.timer
sudo /usr/local/sbin/vps-apply                 # applies the merged change
sudo /usr/local/sbin/vps-apply --status        # shows the transaction and commit
sudo /usr/local/sbin/vps-apply --rollback      # restores the previous bytes
sudo nginx -t && systemctl is-active nginx     # green on the restored config
journalctl -u vps-apply.service -n 30 --no-pager
sudo /usr/local/sbin/vps-apply                 # re-applies the change
sudo systemctl start vps-apply.timer
```

Accept the drill only when the change is visibly gone after `--rollback` and
back after the re-apply. Until it has passed, treat the applier as unproven and
keep an eye on `journalctl -u vps-apply.service`.

## 8. What still needs `sudo` after this

Nothing for the files this repository declares: the timer converges the box
within 15 minutes of a merge. Still outside the applier until the projects are
switched:

- **Project deploy scripts**: they still call their old paths (gunbatte's
  `rsync`/`systemctl`, RumaQ's `rsync`/selfcheck, KajianQ's whole deploy). The
  new gunbatte/rumaq grants allow only `vps-deploy <app>`, so those deploys
  fail closed until the project repos adopt the contract (`docs/DEPLOY.md`
  § Deferred). Coordinate the switch; do not widen the grant to make an old
  deploy pass.
- The project service account `rumaq-scraper`, `/srv` trees, the repository
  deploy private keys and their `authorized_keys` lines (the accounts exist
  after bootstrap; only the owner can paste a public key), and the one-time
  `restic init` (KajianQ's setup path);
- application deploys and secrets (`/etc/*/env`, `/etc/vps/deploy.key`);
- certificates (`certbot --nginx` / `certbot certonly`);
- the `/srv/vps-ops` phase-3 cutover (root-owned dir + doctor), which needs the
  homepage publish removed first — `docs/DEPLOY.md` § `/srv/vps-ops`;
- the live RumaQ timer and `RUMAQ_PUBLISH=true`: already on, and the apply must
  preserve them (never reset from the template);
- enabling branch protection (step 0) — until then the recorded decision lives
  in `/var/lib/vps/protection` and `vps-apply --status` keeps printing the gap.

## 9. Troubleshooting

| Symptom | What it means | What to do |
| --- | --- | --- |
| `no changes to apply` | the box already matches the branch | nothing; `last_pass` records the check |
| `refusing: ... uncommitted or untracked changes` | someone edited the checkout | inspect `git -C /var/lib/vps/repo status`; restore the tracked files, then let the timer run |
| `refusing: commits that are not on origin/main` | an unpushed or unmerged commit is in the checkout | inspect `git log origin/main..HEAD`; do not reset blindly |
| `cannot fetch` | key or known_hosts problem | re-run step 3's `GIT_SSH_COMMAND` by hand and read the ssh error |
| `env file ... must be 0600` | permissions drifted | `chown root:root` and `chmod 600 /etc/kajianq/proxy.env` |
| validation failed | nothing was installed | fix the config in a pull request; the next tick retries |
| install failed, `rollback complete` | the box is back to its previous files | fix the cause; the transaction is in `/var/lib/vps/transactions/` |
| `rollback FAILED` | do not apply again | inspect `/var/lib/vps/transactions/<id>/journal`, restore by hand, then re-run the bootstrap verification |
| `another apply is running` | a previous run is still going | `systemctl status vps-apply.service`; the lock is released when it exits |
| `is not root-owned` / `is writable by a non-root` | the checkout's ownership drifted (clone was made by another account) | `sudo chown -R root:root /var/lib/vps/repo && sudo chmod -R go-w /var/lib/vps/repo` |
| `refusing to arm vps-apply.timer` | no branch-protection decision was recorded | choose an option in step 0; re-run bootstrap with `--accept-unprotected` for option 3 |
