# Bootstrap runbook — install the applier, once

Follow this literally, as root, on the box. It is the only time you need `sudo`
for configuration: after step 6 the timer owns the files this repository
declares, and a merged pull request is the deploy.

Time: about 25 minutes. What it does **not** do: create the project service
accounts, fill secrets, append the repository deploy keys, issue certificates,
or switch the project deploy scripts. It **does** create the four per-app deploy
identities from `vps/identities` and their empty `authorized_keys` files; a
repository's public key is appended in the same session that switches that
repository's deploy (§ 8a), never at bootstrap. Everything else is listed in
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

# 2. root-only env files. RumaQ has ONE file: /etc/rumaq/scraper.env. On the
#    live box the secrets are still at /etc/rumaq-scraper/env, so MOVE that
#    file into place as root immediately before the first apply — never copy
#    the template over it, and never reset RUMAQ_PUBLISH. The applier never
#    installs or rewrites an env file.
sudo install -d -o root -g root -m 0750 /etc/homepage /etc/gunbatte /etc/rumaq
if sudo test -f /etc/rumaq-scraper/env && ! sudo test -e /etc/rumaq/scraper.env; then
    sudo mv /etc/rumaq-scraper/env /etc/rumaq/scraper.env
fi
if sudo test -f /etc/rumaq/scraper.env; then
    sudo chown root:root /etc/rumaq/scraper.env
    sudo chmod 0600 /etc/rumaq/scraper.env
else
    sudo install -o root -g root -m 0600 rumaq/env/scraper.env.example /etc/rumaq/scraper.env
fi
# The installed units still say EnvironmentFile=/etc/rumaq-scraper/env until
# the apply rewrites them. Leave a bridge at that path so a failed or delayed
# apply cannot break the nightly job, selfcheck or the agent. A fresh box has
# no old directory and no old units, so it needs no bridge.
if sudo test -d /etc/rumaq-scraper; then
    if ! sudo test -e /etc/rumaq-scraper/env && ! sudo test -L /etc/rumaq-scraper/env; then
        sudo ln -s /etc/rumaq/scraper.env /etc/rumaq-scraper/env
    fi
    [ "$(sudo readlink -f /etc/rumaq-scraper/env)" = "/etc/rumaq/scraper.env" ] ||
        { echo "the old env path is not the bridge to the new file; stop"; exit 1; }
fi
[ -f /etc/homepage/proxy.env ]  || sudo install -o root -g root -m 0600 homepage/env/proxy.env.example  /etc/homepage/proxy.env
[ -f /etc/gunbatte/proxy.env ]  || sudo install -o root -g root -m 0600 gunbatte/env/proxy.env.example  /etc/gunbatte/proxy.env
# The moved live file must keep its URL and its live publish switch. This must
# print both lines; if either is missing, stop — do not apply.
sudo grep -E '^(RUMAQ_INGEST_URL|RUMAQ_PUBLISH)=' /etc/rumaq/scraper.env
# Fill only the placeholders in files this step created; leave every existing
# value (especially RUMAQ_PUBLISH=true) alone. The template ships
# RUMAQ_INGEST_URL=CHANGE_ME deliberately: an unedited copy refuses the apply
# (§ 4), so it must become the production ingest route.
sudoedit /etc/homepage/proxy.env /etc/gunbatte/proxy.env /etc/rumaq/scraper.env
# Every file is 0600 root:root; the applier refuses a group/other-readable
# env file, a missing required variable, or a value still containing CHANGE_ME.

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
#    links. Do this BEFORE the first apply: gunbatte.service is a `render`
#    row, so the apply rewrites it, and a `link` row refuses to replace a
#    regular `sites-enabled` file (gunbatte's live entry is one).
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

## 3c. Deploy keys are appended per project, at the switch

`bin/bootstrap` creates the four deploy identities with empty
`authorized_keys` files. No repository key is appended here: a repository's key
is added in the same session that switches that repository's deploy to
`vps-deploy`, and the old line is removed from `kajianq-deploy` in that session
(§ 8a). Until then the project keeps deploying as `kajianq-deploy`, so there is
nothing to break and no key left behind in two accounts.

## 4. Confirm the root-only env files

```sh
sudo stat -c '%U:%G %a %n' \
  /etc/kajianq/proxy.env /etc/homepage/proxy.env /etc/gunbatte/proxy.env \
  /etc/rumaq/scraper.env /etc/rumaq
# expect: root:root 600 for every file; /etc/rumaq is root:root 750
sudo grep -c '^KAJIANQ_' /etc/kajianq/proxy.env   # expect 4
id rumaq-scraper                                  # the service account exists
id homepage-deploy gunbatte-deploy rumaq-deploy   # bootstrap created them
sudo grep -q '^RUMAQ_INGEST_URL=' /etc/rumaq/scraper.env && echo "ingest URL present"
sudo grep -q '^RUMAQ_PUBLISH=true$' /etc/rumaq/scraper.env && echo "publish live"
sudo test ! -e /etc/rumaq-scraper/env && echo "old env path moved"
sudo test ! -e /etc/rumaq-scraper/render.env && echo "render.env retired or absent"

# A template value is not a production value. This must print nothing: a
# CHANGE_ME or a documented .example hostname means a file was copied and not
# edited. rumaq's manifest requires RUMAQ_INGEST_URL, so CHANGE_ME is a hard
# refusal; there is no repair helper to fall back to.
sudo grep -nE 'CHANGE_ME|\.example\.(org|com|net)' \
  /etc/homepage/proxy.env /etc/gunbatte/proxy.env /etc/rumaq/scraper.env
```

`/etc/kajianq/proxy.env` must define `KAJIANQ_DOMAIN`, `KAJIANQ_TLS_CERT`,
`KAJIANQ_TLS_KEY` and `KAJIANQ_API_UPSTREAM`; the homepage/gunbatte/rumaq files
must define every `requires` variable in their manifests, and rumaq's
`RUMAQ_INGEST_URL` must be the production ingest route in the same file as its
keys. The applier refuses a file that is missing, not root-owned, readable by
group/other, or still carrying `CHANGE_ME`. `api.env` and `backup.env` are the
application's files and are not read by the applier. RumaQ's `render.env` is no
longer an env row: its hash-pinned `retire|` row removes it during the same
pass, after the new units are installed. After the first apply the old
directory is empty and no helper remains to rewrite the URL.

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

The first apply also retires RumaQ's legacy artifacts: the plan shows
`vps: plan: retire /etc/sudoers.d/rumaq-scraper-deploy (legacy file, pinned
sha256 …)`, plus the two rows for `/usr/local/sbin/rumaq-scraper-ingest-url`
and `/etc/rumaq-scraper/render.env`, and the transaction logs `retired: …` as
each file is deleted. Each row pins the exact bytes the old installer or the
runbook produced; if a file on the box has any other bytes the pass aborts
**before installing anything** and prints both hashes. That is a
stop-and-report condition: do not delete a file by hand and do not edit a
pinned hash without a reviewed pull request. A missing file is already retired
and is a no-op, so the rows stay as standing guards.

### If the apply aborts after the move

The bridge at `/etc/rumaq-scraper/env` is what keeps the old units alive; do not
remove it while diagnosing. To return the box to its pre-cutover state:

```sh
sudo systemctl stop vps-apply.timer       # keep it stopped
sudo rm /etc/rumaq-scraper/env            # the bridge, not a secrets file
sudo mv /etc/rumaq/scraper.env /etc/rumaq-scraper/env
sudo chown root:root /etc/rumaq-scraper/env
sudo chmod 0600 /etc/rumaq-scraper/env
sudo rmdir /etc/rumaq 2>/dev/null || true
```

Then fix the cause, redo § 3b (which recreates the bridge), and run § 5 again.
Do not `rmdir /etc/rumaq-scraper` and do not leave the old units pointing at a
missing file.

### Rolling back this transaction

Keep the bridge in place while rollback runs. `--rollback` restores the old
units, which read `/etc/rumaq-scraper/env`; the bridge continues to serve them.
Only after rollback completes, move the env file back:

```sh
sudo /usr/local/sbin/vps-apply --rollback
sudo rm /etc/rumaq-scraper/env            # the bridge, not a secrets file
sudo mv /etc/rumaq/scraper.env /etc/rumaq-scraper/env
sudo chown root:root /etc/rumaq-scraper/env
sudo chmod 0600 /etc/rumaq-scraper/env
sudo rmdir /etc/rumaq 2>/dev/null || true
```

Do not run a rollback drill against this transaction without that order: the
restored units would point at the moved-away path, and the nightly job,
selfcheck and agent would fail until the file was put back.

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
sudo stat -c '%U:%G %a %n' /etc/rumaq /etc/rumaq/scraper.env
# expected: root:root 750 for the directory and root:root 600 for the file
systemctl cat rumaq-scraper.service rumaq-scraper-agent.service rumaq-scraper-selfcheck.service |
  grep -F 'EnvironmentFile=/etc/rumaq/scraper.env'
# expected: three lines, one per unit
units="rumaq-scraper.service rumaq-scraper-agent.service rumaq-scraper-selfcheck.service"
count="$(systemctl cat ${units} | grep -cF 'EnvironmentFile=/etc/rumaq/scraper.env')"
[ "${count}" -eq 3 ] || { echo "expected 3 EnvironmentFile lines, got ${count}"; exit 1; }
if systemctl cat ${units} | grep -Fq '/etc/rumaq-scraper/'; then
    echo "a unit still names /etc/rumaq-scraper/; stop"; exit 1
fi
sudo grep -E '^(RUMAQ_INGEST_URL|RUMAQ_PUBLISH)=' /etc/rumaq/scraper.env
# expected: the production ingest route and RUMAQ_PUBLISH=true
sudo test ! -e /usr/local/sbin/rumaq-scraper-ingest-url && echo "helper retired"
sudo test ! -e /etc/rumaq-scraper/render.env && echo "render.env retired"
# The new units and the env values above must be verified before the bridge is
# removed. The bridge is a symlink; it is not a secrets file.
if sudo test -L /etc/rumaq-scraper/env; then
    [ "$(sudo readlink -f /etc/rumaq-scraper/env)" = "/etc/rumaq/scraper.env" ] ||
        { echo "the bridge target moved; stop"; exit 1; }
    sudo rm /etc/rumaq-scraper/env
fi
# The old directory is empty after the move and the retirement; remove it in
# this root session (the applier no longer declares or manages it).
sudo rmdir /etc/rumaq-scraper 2>/dev/null || true
sudo ls -l /etc/sudoers.d
# expected: README, kajianq-deploy, homepage-deploy, gunbatte-deploy and
# rumaq-deploy — four grants. rumaq-scraper-deploy (the retired RumaQ grant) is
# gone, and the transaction journal records its previous bytes.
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
- `/srv/vps-ops/doctor.sh` exists and runs (the applier installs it; the
  phase-2 `kajianq-deploy`-owned file in the 2775 directory is transitional,
  and homepage no longer publishes a copy — the phase-3 cutover flips both to
  root:root, see `docs/DEPLOY.md` § `/srv/vps-ops`);
- `/etc/vps/deploy/{homepage,gunbatte,rumaq}.conf` are root:root 0600;
- `/etc/sudoers.d/{homepage,gunbatte,rumaq}-deploy` each name only their own
  identity and app (the per-app grants), and `kajianq-deploy` gained no
  `vps-deploy` line;
- `/etc/sudoers.d/rumaq-scraper-deploy` is gone: `/etc/sudoers.d` holds exactly
  the four grants (`kajianq-deploy`, `homepage-deploy`, `gunbatte-deploy`,
  `rumaq-deploy`) plus the packaged README, and the first transaction's journal
  records the retirement with the old bytes;
- `/etc/rumaq/scraper.env` is root:root 0600, the three rumaq units read exactly
  that path, and `RUMAQ_PUBLISH=true` plus the production `RUMAQ_INGEST_URL` are
  still in it;
- `/usr/local/sbin/rumaq-scraper-ingest-url` and
  `/etc/rumaq-scraper/render.env` are gone (the journal records both
  retirements), and the old `rmdir` left no directory behind;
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
  new gunbatte/rumaq grants allow only `vps-deploy <app>` (deploy, rollback and
  the four bounded service verbs), so those deploys fail closed until the
  project repos adopt the contract (`docs/DEPLOY.md` § Deferred). Coordinate
  the switch; do not widen the grant to make an old deploy pass.
- The project service account `rumaq-scraper`, `/srv` trees, the repository
  deploy private keys and their `authorized_keys` lines (the accounts exist
  after bootstrap; every key is appended at its project's switch, § 8a), and the
  one-time `restic init` (KajianQ's setup path);
- application deploys and secrets (`/etc/*/*.env`, `/etc/vps/deploy.key`);
- certificates (`certbot --nginx` / `certbot certonly`);
- the `/srv/vps-ops` phase-3 cutover (root-owned dir + doctor): homepage no
  longer publishes the file, so the flip is a separate applier change when the
  owner is ready — `docs/DEPLOY.md` § `/srv/vps-ops`;
- the live RumaQ timer, `RUMAQ_PUBLISH=true` and the single
  `/etc/rumaq/scraper.env`: already on/live, and the apply must preserve them
  (never reset from the template, never rewrite the file);
- enabling branch protection (step 0) — until then the recorded decision lives
  in `/var/lib/vps/protection` and `vps-apply --status` keeps printing the gap.

## 8a. Switch one project to its deploy identity

Do one project at a time, after § 6 is accepted, in the same session as that
project's repository change. A repository's key exists in two accounts only
between steps 1 and 3 below; that window is deliberate and ends in the same
session. `kajianq-deploy` keeps KajianQ's key until the phase-3 switch.

The example is homepage; repeat with gunbatte or RumaQ, the identity, key path
and account from `docs/ACCESS.md`.

```sh
# 1. append the repository's public key — and your own key if you deploy by
#    hand — to its own identity. The grant covers this app only, so a manual
#    deploy needs your key on that account too.
sudo -u homepage-deploy tee -a /home/homepage-deploy/.ssh/authorized_keys < ~/.ssh/homepage.pub
sudo -u homepage-deploy tee -a /home/homepage-deploy/.ssh/authorized_keys < ~/.ssh/id_ed25519.pub

# 2. in the homepage repository, switch the CI deploy to `homepage-deploy` and
#    `vps-deploy homepage`, merge, and prove one deploy through that identity.
#    There is no old-path fallback left: the first apply has already made
#    /srv/homepage root:root 0755, so the retired homepage rsync as
#    `kajianq-deploy` fails closed (permission denied creating or replacing an
#    entry), and that account has no `vps-deploy` grant. Keeping the old key
#    line would not keep the old deploy working.

# 3. remove ONLY that key's line from the shared account. This is safe and
#    expected once step 2's deploy is proven: homepage authenticates as
#    `homepage-deploy`, and the retired rsync cannot write the target anyway.
#    The account itself stays for KajianQ's legacy commands until phase 3;
#    only the homepage fingerprint line goes. Match on the key fingerprint,
#    never on the comment or a line number.
fp="$(ssh-keygen -lf ~/.ssh/homepage.pub | awk '{print $2}')"
sudo sh -s -- "$fp" <<'EOS'
set -eu
fp="$1"
file=/home/kajianq-deploy/.ssh/authorized_keys
tmp="$(mktemp)"
removed=0
while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
        '' | '#'*) printf '%s\n' "$line" >>"$tmp"; continue ;;
    esac
    line_fp="$(printf '%s\n' "$line" | ssh-keygen -lf - | awk '{print $2}')"
    if [ "$line_fp" = "$fp" ]; then
        removed=1
        continue
    fi
    printf '%s\n' "$line" >>"$tmp"
done <"$file"
if [ "$removed" -eq 0 ]; then
    rm -f "$tmp"
    echo "no line with fingerprint $fp on $file — already removed"
    exit 0
fi
install -m 600 -o kajianq-deploy -g kajianq-deploy "$tmp" "$file"
rm -f "$tmp"
if ssh-keygen -lf "$file" | awk -v fp="$fp" '$2 == fp { found = 1 } END { exit found ? 0 : 1 }'; then
    echo "fingerprint $fp is still on $file" >&2
    exit 1
fi
echo "removed $fp from $file"
EOS
```

Homepage's rollback is the helper's, not the retired rsync's:

```sh
ssh homepage-deploy@62.83.35.220 'sudo -n /usr/local/sbin/vps-deploy homepage --rollback'
```

The old `kajianq-deploy` key remains authentication for KajianQ's legacy
commands only; it is not a homepage deploy or rollback path. Repeat the same
order for gunbatte and RumaQ, with each project's step-2 proof as its gate.

Then prove each key is in exactly one account. Run it after every switch; it
prints `OK` only when no fingerprint appears twice:

```sh
for home in /home/*-deploy; do
    { sudo ssh-keygen -lf "${home}/.ssh/authorized_keys" 2>/dev/null || true; } |
        awk -v account="${home##*/}" '{ print $2, account }'
done | sort | awk '
    $1 == prev { printf "DUPLICATE key %s in %s and %s\n", $1, prev_account, $2; dup = 1 }
    { prev = $1; prev_account = $2 }
    END { if (!dup) print "OK: every key is in exactly one account"; exit dup }
'
```

Accept the switch only when that command prints the `OK` line and the
per-account listing above it shows the repository key on its new identity. After
RumaQ's switch its old deploy fails closed on every path: its legacy sudo grant
was retired by the first apply, and the code tree is owned by the service user.

## 9. Troubleshooting

| Symptom | What it means | What to do |
| --- | --- | --- |
| `no changes to apply` | the box already matches the branch | nothing; `last_pass` records the check |
| `refusing: ... uncommitted or untracked changes` | someone edited the checkout | inspect `git -C /var/lib/vps/repo status`; restore the tracked files, then let the timer run |
| `refusing: commits that are not on origin/main` | an unpushed or unmerged commit is in the checkout | inspect `git log origin/main..HEAD`; do not reset blindly |
| `cannot fetch` | key or known_hosts problem | re-run step 3's `GIT_SSH_COMMAND` by hand and read the ssh error |
| `env file ... must be 0600` | permissions drifted | `chown root:root` and `chmod 600 /etc/kajianq/proxy.env` (or the named file) |
| `still carries the CHANGE_ME template value` | an env file was copied from its template and not edited | fill the value in the named file (§ 3b/§ 4), then let the next pass run |
| `env file /etc/rumaq/scraper.env is missing` | the cutover move did not happen, or the apply aborted after it | move the live `/etc/rumaq-scraper/env` to `/etc/rumaq/scraper.env` as root (§ 3b); never copy the template over it. If the apply aborted after the move, follow § 5's failure branch instead of deleting the bridge |
| `refusing to retire /etc/sudoers.d/rumaq-scraper-deploy: sha256 is ...` | the legacy grant's bytes are not the pinned ones (hand edit or another RumaQ revision) | stop and report both hashes; compare the file with RumaQ's `scraper/provision/vps/sudoers/rumaq-scraper-deploy`; never delete it by hand |
| `refusing to retire /usr/local/sbin/rumaq-scraper-ingest-url: sha256 is ...` | the live helper is not the applier-installed source this row pins | stop and report both hashes; do not delete it by hand and do not edit the pin without a reviewed pull request |
| `refusing to retire /etc/rumaq-scraper/render.env: sha256 is ...` | `render.env` is not the runbook-produced file the row pins | stop and report both hashes; do not delete it by hand and do not edit the pin without a reviewed pull request |
| validation failed | nothing was installed | fix the config in a pull request; the next tick retries |
| install failed, `rollback complete` | the box is back to its previous files | fix the cause; the transaction is in `/var/lib/vps/transactions/` |
| `rollback FAILED` | do not apply again | inspect `/var/lib/vps/transactions/<id>/journal`, restore by hand, then re-run the bootstrap verification |
| `another apply is running` | a previous run is still going | `systemctl status vps-apply.service`; the lock is released when it exits |
| `is not root-owned` / `is writable by a non-root` | the checkout's ownership drifted (clone was made by another account) | `sudo chown -R root:root /var/lib/vps/repo && sudo chmod -R go-w /var/lib/vps/repo` |
| `refusing to arm vps-apply.timer` | no branch-protection decision was recorded | choose an option in step 0; re-run bootstrap with `--accept-unprotected` for option 3 |
