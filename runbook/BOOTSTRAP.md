# Bootstrap runbook — install the applier, once

Follow this literally, as root, on the box. It installs the applier and timer,
verifies the first apply, drills a rollback, cuts RumaQ's env over, and switches
each project to its own deploy identity. It does not fill application secrets,
issue certificates or edit app repositories. Grammar
[docs/APPLIER.md](../docs/APPLIER.md), grants [docs/ACCESS.md](../docs/ACCESS.md),
contract [docs/DEPLOY.md](../docs/DEPLOY.md).

## 0. Prerequisites

- Debian with nginx, systemd and Postgres already serving KajianQ; `git`,
  `logrotate`, `nginx`, `systemd-analyze`, `visudo`, `rsync`, `curl` installed
  (`shellcheck` optional on the box; CI lints).
- Branch protection decided before anyone else gets write access:

        gh api repos/ahaqqu/vps/branches/main/protection >/dev/null && echo protected

  If it fails with an upgrade message, protection is unavailable on this private
  repository's plan. Choose: make the repository public; upgrade to GitHub Pro;
  or accept the gap with one writer who never pushes to `main`. Option 3 is
  explicit: `bin/bootstrap` refuses to arm the timer without
  `--accept-unprotected`, recording the decision in `/var/lib/vps/protection`;
  `vps-apply --status` repeats it. Risk: [ACCESS](../docs/ACCESS.md).

## 1. Read-only deploy key (root, on the box)

    sudo install -d -o root -g root -m 0700 /etc/vps
    sudo ssh-keygen -t ed25519 -N '' -C 'vps-applier (read-only)' -f /etc/vps/deploy.key
    sudo cat /etc/vps/deploy.key.pub

Add it to GitHub (**Settings → Deploy keys → Add deploy key**) with **"Allow
write access" unchecked**: the applier only fetches, and a write-enabled key
would let a compromised box rewrite the branch it trusts.

## 2. Pin GitHub's host key

    sudo install -d -o root -g root -m 0755 /var/lib/vps
    ssh-keyscan -t ed25519 github.com | sudo tee /var/lib/vps/known_hosts >/dev/null
    sudo chmod 0644 /var/lib/vps/known_hosts
    ssh-keygen -lf /var/lib/vps/known_hosts

Compare with GitHub's published Ed25519 fingerprint
`SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU` (re-check
<https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints>);
a mismatch is a stop.

## 3. Clone to the canonical path

    sudo GIT_SSH_COMMAND='ssh -i /etc/vps/deploy.key -o IdentitiesOnly=yes \
      -o UserKnownHostsFile=/var/lib/vps/known_hosts -o StrictHostKeyChecking=yes' \
      git clone git@github.com:ahaqqu/vps.git /var/lib/vps/repo
    sudo git -C /var/lib/vps/repo status --short   # must print nothing
    sudo git -C /var/lib/vps/repo log --oneline -1
    sudo find /var/lib/vps/repo -xdev \( ! -user root -o -perm /022 \) -print
    # expect no output; fix with:
    #   sudo chown -R root:root /var/lib/vps/repo && sudo chmod -R go-w /var/lib/vps/repo

The checkout holds code root executes: the wrapper re-checks ownership before
executing anything, and the applier re-checks the whole tree. Run it through
`/usr/local/sbin/vps-apply`, never `repo/bin/apply` (`bin/bootstrap` is the
one-time exception before the wrapper exists).

## 4. One-time host setup (before the first apply)

    cd /var/lib/vps/repo
    id -u rumaq-scraper >/dev/null 2>&1 ||
      sudo useradd --system --home-dir /var/lib/rumaq-scraper --shell /usr/sbin/nologin rumaq-scraper
    sudo install -d -o root -g root -m 0750 /etc/homepage /etc/gunbatte /etc/rumaq
    [ -f /etc/homepage/proxy.env ] || sudo install -o root -g root -m 0600 homepage/env/proxy.env.example /etc/homepage/proxy.env
    [ -f /etc/gunbatte/proxy.env ] || sudo install -o root -g root -m 0600 gunbatte/env/proxy.env.example /etc/gunbatte/proxy.env
    sudoedit /etc/homepage/proxy.env /etc/gunbatte/proxy.env
    # fill placeholders; the applier refuses a missing value, a loose file and CHANGE_ME.
    sudo mv /etc/logrotate.d/nginx /etc/logrotate.d/nginx.disabled; sudo mv /etc/logrotate.d/postgresql-common /etc/logrotate.d/postgresql-common.disabled

Do **not** disable or enable `rumaq-scraper.timer`: it is live production. Record its next elapse now so § 7 can prove it did not move:

    systemctl is-enabled rumaq-scraper.timer     # expected: enabled
    systemctl is-active rumaq-scraper.timer      # expected: active
    systemctl list-timers rumaq-scraper.timer --no-pager   # record NEXT

Before the first apply, confirm each `sites-enabled/` entry is the symlink the
manifest declares; a `link` row refuses to replace a regular file.

    ls -l /etc/nginx/sites-enabled/homepage.conf /etc/nginx/sites-enabled/gunbatte.conf
    # expected: -> /etc/nginx/sites-available/<name>.conf
    sudo cmp /etc/nginx/sites-available/gunbatte.conf /etc/nginx/sites-enabled/gunbatte.conf
    # byte-identical: move the enabled copy aside for the applier's link
    #   sudo install -d -o root -g root -m 0700 /root/vps-pre
    #   sudo mv /etc/nginx/sites-enabled/gunbatte.conf /root/vps-pre/gunbatte-enabled.conf
    # different: copy the reviewed live file into sites-available, nginx -t, then move
    # the enabled copy aside. Never link a file without the live TLS blocks.

## 5. RumaQ env cutover — move, bridge, apply, unbridge

The change that installs `/etc/rumaq/scraper.env` replaces units that still read
`/etc/rumaq-scraper/env`; a bridge keeps the old path resolving until the new
units land. **Stop the applier timer first**, and merge only with the bridge up.

    sudo systemctl stop vps-apply.timer
    sudo install -d -o root -g root -m 0750 /etc/rumaq /etc/rumaq-scraper
    if sudo test -f /etc/rumaq-scraper/env && ! sudo test -e /etc/rumaq/scraper.env; then
        sudo mv /etc/rumaq-scraper/env /etc/rumaq/scraper.env
    elif ! sudo test -f /etc/rumaq/scraper.env; then
        sudo install -o root -g root -m 0600 /var/lib/vps/repo/rumaq/env/scraper.env.example /etc/rumaq/scraper.env
        sudoedit /etc/rumaq/scraper.env   # fill GEMINI_API_KEY, ingest URL and secret
    fi
    sudo chown root:root /etc/rumaq/scraper.env && sudo chmod 0600 /etc/rumaq/scraper.env
    sudo test ! -e /etc/rumaq-scraper/env && sudo ln -s /etc/rumaq/scraper.env /etc/rumaq-scraper/env
    # if the old path still exists, move it first; the link must never replace a file
    sudo cmp /etc/rumaq-scraper/env /etc/rumaq/scraper.env
    sudo grep -E '^(RUMAQ_INGEST_URL|RUMAQ_PUBLISH)=' /etc/rumaq/scraper.env
    # both lines; RUMAQ_PUBLISH=true unchanged. If not, stop.

Apply, verify the three units, then unbridge:

    sudo /usr/local/sbin/vps-apply
    systemctl cat rumaq-scraper.service rumaq-scraper-agent.service rumaq-scraper-selfcheck.service |
      grep -F 'EnvironmentFile=/etc/rumaq/scraper.env'
    # three lines, one per unit; no unit names /etc/rumaq-scraper
    sudo rm /etc/rumaq-scraper/env
    sudo rmdir /etc/rumaq-scraper

**Failure branch** — the apply refused or rolled itself back: keep the bridge and
the timer stopped, move the env back, repair in a pull request (never hand-edit
an installed unit):

    sudo rm /etc/rumaq-scraper/env
    sudo mv /etc/rumaq/scraper.env /etc/rumaq-scraper/env
    sudo chown root:root /etc/rumaq-scraper/env && sudo chmod 0600 /etc/rumaq-scraper/env

**Rollback branch** — the transaction applied but must be undone: `--rollback`
restores old units that read the old path, so the bridge must exist when it runs.
Move the env back afterwards and keep the timer stopped:

    # if § 5 already unbridged, first: sudo mkdir -p /etc/rumaq-scraper && sudo ln -s /etc/rumaq/scraper.env /etc/rumaq-scraper/env
    sudo /usr/local/sbin/vps-apply --rollback    # bridge still in place
    sudo rm /etc/rumaq-scraper/env
    sudo mv /etc/rumaq/scraper.env /etc/rumaq-scraper/env
    sudo chown root:root /etc/rumaq-scraper/env && sudo chmod 0600 /etc/rumaq-scraper/env

The manifest keeps hash-pinned `retire|` rows for the legacy grant, the
ingest-url helper and `render.env`; a mismatch aborts before anything is
written — stop and report, never delete by hand or edit a pin without a
reviewed PR. A missing file is a no-op, so the rows stay as guards.

## 6. Bootstrap

Preview, then run; add `--accept-unprotected` only if § 0 chose option 3.

    sudo /var/lib/vps/repo/bin/bootstrap --dry-run
    sudo /var/lib/vps/repo/bin/bootstrap

It records the branch-protection decision (or refuses with the three options),
verifies the checkout is the protected branch, root-owned, clean and equal to
`origin/main`, installs `/usr/local/sbin/vps-apply` and the unit, and runs the
**first apply through systemd**. The `enable_now` row arms the timer on a
successful apply; the **second** `vps-apply` is the no-op `last_pass` that proves
convergence — run it before accepting § 7.

## 7. Verify

    systemctl list-timers vps-apply.timer --no-pager    # active (waiting)
    sudo /usr/local/sbin/vps-apply --status              # applied <commit>
    sudo /usr/local/sbin/vps-apply                       # second pass: last_pass
    systemctl is-enabled kajianq-api.service kajianq-cron.timer kajianq-backup.timer gunbatte.service rumaq-scraper-agent.service
    systemctl is-enabled rumaq-scraper.timer && systemctl is-active rumaq-scraper.timer
    systemctl list-timers rumaq-scraper.timer --no-pager # NEXT unchanged from § 4
    sudo nginx -t && bash /srv/vps-ops/doctor.sh
    sudo stat -c '%U:%G %a %n' /etc/rumaq /etc/rumaq/scraper.env   # root:root 750 / 600
    sudo ls -l /etc/sudoers.d                                     # 4 grants + README
    sudo journalctl -u vps-apply.service -n 40 --no-pager

Accept only when: the timer is active, the unit's last run is `successful`, the
applied commit equals `git -C /var/lib/vps/repo rev-parse HEAD`, and the second
pass reports `last_pass`; `nginx -t` is green and the API health check answers;
`/usr/local/sbin/vps-deploy`, `/usr/local/lib/vps-deploy-config.sh`,
`/srv/vps-ops/doctor.sh` and `/etc/vps/deploy/*.conf` are installed and
root-owned (posture `ahaqqu:kajianq-deploy 2775`); each
`/etc/sudoers.d/*-deploy` names only its own identity and app, `kajianq-deploy`
gained no `vps-deploy` line, and exactly four grants exist;
`/etc/rumaq/scraper.env` is root:root 0600, the three units read it,
`RUMAQ_PUBLISH=true` and the production `RUMAQ_INGEST_URL` survive, the retired
files are gone, and the rumaq timer is still enabled + active with an unchanged
NEXT; the journal contains no `ERROR`.

## 8. Rollback drill

The first apply installed the applier and timer, so roll it back only on the
first **subsequent** merged change (e.g. a logrotate edit), with the timer stopped:

    sudo systemctl stop vps-apply.timer
    sudo /usr/local/sbin/vps-apply                 # applies the merged change
    sudo /usr/local/sbin/vps-apply --rollback      # restores previous bytes
    sudo nginx -t && systemctl is-active nginx     # green on restored config
    journalctl -u vps-apply.service -n 30 --no-pager
    sudo /usr/local/sbin/vps-apply                 # re-applies
    sudo systemctl start vps-apply.timer

Accept only when the change is visibly gone after `--rollback` and back after
the re-apply; until then the applier is unproven.

## 9. Switch one project to its deploy identity

One project at a time, after § 7, in the same session as its repository change.
The key is in two accounts only between steps 1 and 3, and that window ends in
the same session. `kajianq-deploy` keeps KajianQ's key. Example: homepage; repeat
with gunbatte or RumaQ using [ACCESS](../docs/ACCESS.md).

    # 1. append the repository's key and your own (for manual deploys) to its identity
    sudo -u homepage-deploy tee -a /home/homepage-deploy/.ssh/authorized_keys < ~/.ssh/homepage.pub
    sudo -u homepage-deploy tee -a /home/homepage-deploy/.ssh/authorized_keys < ~/.ssh/id_ed25519.pub

    # 2. switch the homepage repository's CI deploy to `homepage-deploy` /
    #    `vps-deploy homepage`, merge, and prove one deploy. No old-path fallback:
    #    /srv/homepage is root:root 0755, so the retired rsync as `kajianq-deploy`
    #    fails closed and has no `vps-deploy` grant.

    # 3. remove ONLY that key's line from the shared account, by fingerprint.
    fp="$(ssh-keygen -lf ~/.ssh/homepage.pub | awk '{print $2}')"
    sudo sh -s -- "$fp" <<'EOS'
    set -eu
    fp=$1; file=/home/kajianq-deploy/.ssh/authorized_keys; tmp=$(mktemp)
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) ;; *) [ "$(printf '%s\n' "$line" | ssh-keygen -lf - | awk '{print $2}')" = "$fp" ] && continue ;; esac
        printf '%s\n' "$line"
    done <"$file" >"$tmp"
    install -m 600 -o kajianq-deploy -g kajianq-deploy "$tmp" "$file"; rm -f "$tmp"
    ! ssh-keygen -lf "$file" | awk -v fp="$fp" '$2 == fp { found = 1 } END { exit found ? 0 : 1 }'
    EOS

After every switch, prove each key is in exactly one account; it prints `OK`
only when no fingerprint appears twice:

    for home in /home/*-deploy; do
        { sudo ssh-keygen -lf "${home}/.ssh/authorized_keys" 2>/dev/null || true; } |
            awk -v a="${home##*/}" '{print $2, a}'
    done | sort | awk '
        $1 == p { printf "DUPLICATE %s in %s and %s\n", $1, pa, $2; d=1 } { p=$1; pa=$2 }
        END { if (!d) print "OK: every key is in exactly one account"; exit d }'

Accept only when that prints `OK` and the listing shows the repository key on its
new identity; repeat for gunbatte and RumaQ, with each step-2 proof as the gate.

## 10. Troubleshooting

| Symptom | What it means | What to do |
| --- | --- | --- |
| `refusing: ... uncommitted or untracked changes` | someone edited the checkout | inspect `git -C /var/lib/vps/repo status`; restore the tracked files |
| `refusing: commits that are not on origin/main` | an unpushed or unmerged commit is in the checkout | inspect `git log origin/main..HEAD`; do not reset blindly |
| `cannot fetch` | key or `known_hosts` problem | re-run step 3's `GIT_SSH_COMMAND` and read the ssh error |
| `env file ... must be 0600` | permissions drifted | `chown root:root` and `chmod 600` the named file |
| `still carries the CHANGE_ME template value` | an env file was copied but not edited | fill the value in the named file (§ 4/§ 5) |
| `env file /etc/rumaq/scraper.env is missing` | the cutover move did not happen | do § 5; never copy the template over a live file |
| `refusing to retire <path>: sha256 is ...` | a pinned legacy file has other bytes | stop and report both hashes; never delete by hand or edit the pin |
| validation or install failed (`rollback complete`) | nothing was installed, or the previous files are back | fix the cause in a pull request; the transaction is in `/var/lib/vps/transactions/` |
| `rollback FAILED` | do not apply again | inspect `transactions/<id>/journal`, restore by hand, then re-run § 7 |
| `another apply is running` | a previous run is still going | `systemctl status vps-apply.service`; the lock releases when it exits |
| `is not root-owned` / `is writable by a non-root` | the checkout's ownership drifted | `sudo chown -R root:root /var/lib/vps/repo && sudo chmod -R go-w /var/lib/vps/repo` |
| `refusing to arm vps-apply.timer` | no branch-protection decision was recorded | choose an option in § 0; re-run bootstrap with `--accept-unprotected` for option 3 |
