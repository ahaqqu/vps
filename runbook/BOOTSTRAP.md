# Bootstrap runbook — install the applier, once

Follow this literally, as root, on the box. It installs the applier and timer, verifies the first apply, drills a
rollback, cuts RumaQ's env over, and switches each project to its own deploy identity. It does not fill application
secrets, issue certificates or edit app repositories. Grammar [docs/APPLIER.md](../docs/APPLIER.md), grants
[docs/ACCESS.md](../docs/ACCESS.md), contract [docs/DEPLOY.md](../docs/DEPLOY.md).

## 0. Prerequisites

- Debian with nginx, systemd and Postgres already serving KajianQ; `git`, `logrotate`, `nginx`, `poppler-utils`,
  `systemd-analyze`, `visudo`, `rsync`, `curl` installed (`shellcheck` optional on the box; CI lints).
- Branch protection decided before anyone else gets write access:

        gh api repos/ahaqqu/vps/branches/main/protection >/dev/null && echo protected

  If it fails with an upgrade message, protection is unavailable on this private repository's plan: make the
  repository public, upgrade to GitHub Pro, or accept the gap with one writer who never pushes to `main` (option 3
  is explicit: `bin/bootstrap` refuses to arm the timer without `--accept-unprotected`, recording the decision in
  `/var/lib/vps/protection`; `vps-apply --status` repeats it). Risk: [ACCESS](../docs/ACCESS.md).

## 1. Read-only deploy key (root, on the box)

    sudo install -d -o root -g root -m 0700 /etc/vps
    sudo ssh-keygen -t ed25519 -N '' -C 'vps-applier (read-only)' -f /etc/vps/deploy.key
    sudo cat /etc/vps/deploy.key.pub

Add it to GitHub (**Settings → Deploy keys → Add deploy key**) with **"Allow write access" unchecked**: the applier
only fetches, and a write-enabled key would let a compromised box rewrite the branch it trusts.

## 2. Pin GitHub's host key

    sudo install -d -o root -g root -m 0755 /var/lib/vps
    ssh-keyscan -t ed25519 github.com | sudo tee /var/lib/vps/known_hosts >/dev/null
    sudo chmod 0644 /var/lib/vps/known_hosts
    ssh-keygen -lf /var/lib/vps/known_hosts

Compare with GitHub's published Ed25519 fingerprint
`SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU` (re-check
<https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints>); a mismatch is a stop.

## 3. Clone to the canonical path

    sudo GIT_SSH_COMMAND='ssh -i /etc/vps/deploy.key -o IdentitiesOnly=yes \
      -o UserKnownHostsFile=/var/lib/vps/known_hosts -o StrictHostKeyChecking=yes' \
      git clone git@github.com:ahaqqu/vps.git /var/lib/vps/repo
    sudo git -C /var/lib/vps/repo status --short   # must print nothing
    sudo git -C /var/lib/vps/repo log --oneline -1
    sudo find /var/lib/vps/repo -xdev \( ! -user root -o -perm /022 \) -print
    # expect no output; fix with:
    #   sudo chown -R root:root /var/lib/vps/repo && sudo chmod -R go-w /var/lib/vps/repo

The checkout holds code root executes: the wrapper re-checks ownership before executing anything, and the applier
re-checks the whole tree. Run it through `/usr/local/sbin/vps-apply`, never `repo/bin/apply` (`bin/bootstrap` is the
one-time exception).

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

Do **not** start or enable `rumaq-scraper.timer`: the manifest declares it paused (`disable_now`). Record its state so § 7 can prove the pause held:

    systemctl is-enabled rumaq-scraper.timer     # expected: disabled
    systemctl is-active rumaq-scraper.timer      # expected: inactive
    systemctl list-timers rumaq-scraper.timer --no-pager   # expected: no NEXT

Before the first apply, confirm each `sites-enabled/` entry is the symlink the manifest declares; a `link` row refuses to replace a regular file.

    ls -l /etc/nginx/sites-enabled/homepage.conf /etc/nginx/sites-enabled/gunbatte.conf
    # expected: -> /etc/nginx/sites-available/<name>.conf
    sudo cmp /etc/nginx/sites-available/gunbatte.conf /etc/nginx/sites-enabled/gunbatte.conf
    # byte-identical: move the enabled copy aside for the applier's link
    #   sudo install -d -o root -g root -m 0700 /root/vps-pre
    #   sudo mv /etc/nginx/sites-enabled/gunbatte.conf /root/vps-pre/gunbatte-enabled.conf
    # different: copy the reviewed live file into sites-available, nginx -t, then move the enabled copy aside.
    # Never link a file without the live TLS blocks.

## 5. RumaQ env cutover — move, bridge, apply, unbridge

The change that installs `/etc/rumaq/scraper.env` replaces units that still read `/etc/rumaq-scraper/env`; a bridge
keeps the old path resolving until the new units land. **Stop the applier timer first**, and merge only with the bridge up.

    sudo systemctl stop vps-apply.timer
    sudo install -d -o root -g root -m 0750 /etc/rumaq /etc/rumaq-scraper
    if sudo test -f /etc/rumaq-scraper/env && ! sudo test -e /etc/rumaq/scraper.env; then
        sudo mv /etc/rumaq-scraper/env /etc/rumaq/scraper.env
    elif ! sudo test -f /etc/rumaq/scraper.env; then
        sudo install -o root -g root -m 0600 /var/lib/vps/repo/rumaq/env/scraper.env.example /etc/rumaq/scraper.env
        sudoedit /etc/rumaq/scraper.env   # fill OPEN_ROUTER_KEY, ingest URL and secret
    fi
    sudo chown root:root /etc/rumaq/scraper.env && sudo chmod 0600 /etc/rumaq/scraper.env
    sudo test ! -e /etc/rumaq-scraper/env && sudo ln -s /etc/rumaq/scraper.env /etc/rumaq-scraper/env
    # if the old path still exists, move it first; the link must never replace a file
    sudo cmp /etc/rumaq-scraper/env /etc/rumaq/scraper.env
    sudo grep -E '^(RUMAQ_INGEST_URL|RUMAQ_PUBLISH)=' /etc/rumaq/scraper.env
    # both lines; RUMAQ_PUBLISH=true unchanged. If not, stop.

Apply, verify the three units, then unbridge:

    sudo /usr/local/sbin/vps-apply
    units='rumaq-scraper.service rumaq-scraper-agent.service rumaq-scraper-selfcheck.service'
    n=$(systemctl cat $units | grep -cF 'EnvironmentFile=/etc/rumaq/scraper.env')
    [ "$n" -eq 3 ] || { echo "STOP: expected 3 EnvironmentFile lines, got $n"; exit 1; }
    systemctl cat $units | grep -Fq '/etc/rumaq-scraper/' &&
        { echo "STOP: a unit still names /etc/rumaq-scraper/"; exit 1; }
    sudo rm /etc/rumaq-scraper/env
    sudo rmdir /etc/rumaq-scraper

**Failure branch** — the apply refused or rolled itself back: keep the bridge and the timer stopped, move the env
back, repair in a pull request (never hand-edit an installed unit):

    sudo rm /etc/rumaq-scraper/env
    sudo mv /etc/rumaq/scraper.env /etc/rumaq-scraper/env
    sudo chown root:root /etc/rumaq-scraper/env && sudo chmod 0600 /etc/rumaq-scraper/env

**Rollback branch** — the transaction applied but must be undone: `--rollback` restores units that read the old path,
so the bridge must exist when it runs. Move the env back afterwards and keep the timer stopped:

    # if § 5 already unbridged, first: sudo mkdir -p /etc/rumaq-scraper && sudo ln -s /etc/rumaq/scraper.env /etc/rumaq-scraper/env
    sudo /usr/local/sbin/vps-apply --rollback    # bridge still in place
    sudo rm /etc/rumaq-scraper/env
    sudo mv /etc/rumaq/scraper.env /etc/rumaq-scraper/env
    sudo chown root:root /etc/rumaq-scraper/env && sudo chmod 0600 /etc/rumaq-scraper/env

The manifest keeps hash-pinned `retire|` rows for the legacy grant, the ingest-url helper and `render.env`; a mismatch
aborts before anything is written — stop and report, never delete by hand or edit a pin without a reviewed PR. A
missing file is a no-op, so the rows stay as guards.

## 6. Bootstrap

Preview, then run; add `--accept-unprotected` only if § 0 chose option 3.

    sudo /var/lib/vps/repo/bin/bootstrap --dry-run
    sudo /var/lib/vps/repo/bin/bootstrap

It records the branch-protection decision (or refuses with the three options), verifies the checkout is `main`,
root-owned, clean and equal to `origin/main`, installs `/usr/local/sbin/vps-apply` and the unit, and runs the **first
apply through systemd**. The `enable_now` row arms the timer on a successful apply; the **second** `vps-apply` is the
no-op `last_pass` that proves convergence — run it before accepting § 7.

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

Accept only when: the timer is active, the unit's last run is `successful`, the applied commit equals
`git -C /var/lib/vps/repo rev-parse HEAD`, and the second pass reports `last_pass`; `nginx -t` is green and the API
health check answers; `/usr/local/sbin/vps-deploy`, `/usr/local/lib/vps-deploy-config.sh` and `/etc/vps/deploy/*.conf`
are root-owned; `/srv/vps-ops` and `doctor.sh` are `root:root 755`; each `/etc/sudoers.d/*-deploy` names only its own
identity and app, `kajianq-deploy` may run `vps-deploy kajianq` and `--rollback`, its four service verbs, the cron
start and the two diagnostics, and four grants exist; `/etc/rumaq/scraper.env` is root:root 0600, the three units read it, `RUMAQ_PUBLISH=true` and the
production `RUMAQ_INGEST_URL` survive, the retired files are gone, `rumaq-scraper.timer` and
`rumaq-scraper-agent.service` are **not enabled + inactive** with no NEXT; the journal contains no `ERROR`.

## 8. Rollback drill

The first apply installed the applier and timer, so roll it back only on the first **subsequent** merged change (e.g. a logrotate edit), with the timer stopped:

    sudo systemctl stop vps-apply.timer
    sudo /usr/local/sbin/vps-apply                 # applies the merged change
    sudo /usr/local/sbin/vps-apply --rollback      # restores previous bytes
    sudo journalctl -u vps-apply.service -n 30 --no-pager
    sudo nginx -t && systemctl is-active nginx     # green on restored config
    sudo /usr/local/sbin/vps-apply                 # re-applies
    sudo systemctl start vps-apply.timer

Accept only when the change is visibly gone after `--rollback` and back after the re-apply; until then the applier is unproven.

## 9. Switch one project to its deploy identity

One project at a time, after § 7, in the same session as its repository change; the key is in two accounts only
between steps 1 and 3. Example: homepage, then gunbatte or RumaQ with [ACCESS](../docs/ACCESS.md); `kajianq-deploy` keeps KajianQ's key.

    # 1. append the repository's key and your own (for manual deploys) to its identity
    sudo -u homepage-deploy tee -a /home/homepage-deploy/.ssh/authorized_keys < ~/.ssh/homepage-deploy.pub
    sudo -u homepage-deploy tee -a /home/homepage-deploy/.ssh/authorized_keys < ~/.ssh/id_ed25519.pub

    # 2. switch the homepage repository's CI deploy to `homepage-deploy` /
    #    `vps-deploy homepage`, merge, and prove one deploy. No old-path fallback:
    #    /srv/homepage is root:root 0755, so an rsync as `kajianq-deploy` fails
    #    closed, and that account may only run its grant.

    # 3. remove ONLY that key's line from the shared account, by fingerprint.
    fp="$(ssh-keygen -lf ~/.ssh/homepage-deploy.pub | awk '{print $2}')"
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

Accept only when that prints `OK` and the listing shows the repository key on its new identity; repeat for gunbatte and RumaQ, with each step-2 proof as the gate.

## 10. RumaQ v2 one-time setup (one sitting)

One sitting, once, as `ahaqqu` in an interactive SSH session on the box, after
the pull requests for the database and for the three v2 units are both applied
(`sudo /usr/local/sbin/vps-apply --status` names the later commit). The applier
has no SQL verb, so this is the only host work done by hand:
[`rumaq/postgres/bootstrap.sql`](../rumaq/postgres/bootstrap.sql) is its
reviewed input. Stop at the first unexpected output. Every step is safe to
repeat, except that a password set again replaces the old one. On a fresh-box
rerun every applier pass refuses until steps 2-5 and § 12's first dispatch are
done — the activation starts the v2 app units, and neither the database nor the
swapped tree they need exists yet; by design, not breakage.

Three passwords are set here. None may appear in a file (its own env file
excepted), a shell history entry or a process argument list, so each one is
generated into the clipboard, typed at a prompt that does not echo, and pasted.

**1. Pre-checks** (read-only; each command prints its expected line, or stop):

    systemctl is-enabled rumaq-scraper.timer rumaq-scraper-agent.service
    # disabled, disabled
    systemctl is-active rumaq-scraper.timer rumaq-scraper-agent.service
    # inactive, inactive
    sudo -u postgres psql -X -Atc "SELECT version()"
    # PostgreSQL 17.x on x86_64-pc-linux-gnu
    sudo -u postgres psql -X -Atc "SHOW password_encryption"
    # scram-sha-256
    sudo -u postgres psql -X -Atc "SELECT pg_encoding_to_char(encoding) FROM pg_database WHERE datname = 'template1'"
    # UTF8
    sudo -u postgres psql -X -Atc "SELECT name, default_version FROM pg_available_extensions WHERE name IN ('vector', 'pg_trgm') ORDER BY 1"
    # pg_trgm|1.6   then   vector|0.8.0
    sudo -u postgres psql -X -Atc "SELECT count(*) FROM pg_database WHERE datname = 'rumaq'"
    # 0 the first time, 1 on a repeat
    sudo -u postgres psql -X -Atc "SELECT count(*) FROM pg_roles WHERE rolname LIKE 'rumaq\_%'"
    # 0 the first time, 3 on a repeat
    sudo -u postgres psql -X -Atc "SELECT rolname FROM pg_roles WHERE rolsuper ORDER BY 1"
    # postgres   (any other name: report it; it bypasses every privilege below)
    sudo -u postgres test -r /var/lib/vps/repo/rumaq/postgres/bootstrap.sql && echo readable
    # readable
    systemctl is-enabled rumaq-web-api.service rumaq-worker.service rumaq-migrate.service
    # enabled, enabled, static: the activation pull request is applied
    # (inside the refusal window above the two app units read disabled, disabled, static)

Not UTF8, an extension missing, or a `rumaq` database on a first run: stop and
report. Do not continue and do not drop anything.

**2. Apply the file** (the command the CI gate runs):

    sudo -u postgres psql -X -v ON_ERROR_STOP=1 \
      -f /var/lib/vps/repo/rumaq/postgres/bootstrap.sql

Expected: three `CREATE ROLE`, `CREATE DATABASE`, two `CREATE SCHEMA`, two
`CREATE EXTENSION`, then `ALTER`, `REVOKE` and `GRANT` lines and three tables
(three roles with `f` in every privilege column; two schemas owned by
`rumaq_migrator`; `pg_trgm 1.6` and `vector 0.8.0`). On an `ERROR` line, fix
the cause and run it again: a partial run leaves nothing to clean up. A repeat
prints four `NOTICE: ... already exists, skipping` lines and no `CREATE` line.

**3. Set the three passwords.** For each role in turn — `rumaq_migrator`,
`rumaq_app`, `rumaq_readonly` — generate on the laptop, type on the box:

    # laptop: 64 hex characters (256 bits) into the clipboard only; nothing
    # is printed, written to a file or passed as an argument
    openssl rand -hex 32 | tr -d '\n' | wl-copy    # or: xclip -selection clipboard
    wl-paste | tr -d '\n' | wc -c                 # 64
    # box: paste at both prompts. Input is not echoed; psql sends the server
    # only the hashed verifier
    sudo -u postgres psql -X -c '\password rumaq_migrator'

Repeat the three commands with `rumaq_app`, then `rumaq_readonly`. Hex
characters need no percent-encoding in a URL. `rumaq_readonly` has no env file:
store its value in the password manager before the clipboard changes. Run
`\password` only in this interactive session — with input not from a terminal
psql reads an empty password, clears it and still exits 0 (psql 17.6).

**4. Create the two service accounts.** No manifest verb creates a user and
the applier does not: like `rumaq-scraper` (§ 4), each comes from one line.

    id -u rumaq-app >/dev/null 2>&1 ||
      sudo useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin rumaq-app
    id -u rumaq-migrate >/dev/null 2>&1 ||
      sudo useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin rumaq-migrate
    getent passwd rumaq-app rumaq-migrate
    # two lines, each ending in /usr/sbin/nologin

**5. Create the three env files** from the committed templates, then paste the
passwords from step 3. The units load these files and nothing else.

    sudo install -d -o root -g root -m 0750 /etc/rumaq-app
    for f in web-api worker migrate; do
      sudo test -e "/etc/rumaq-app/$f.env" ||
        sudo install -o root -g root -m 0600 "/var/lib/vps/repo/rumaq/env/$f.env.example" "/etc/rumaq-app/$f.env"
    done
    sudoedit /etc/rumaq-app/web-api.env    # replace CHANGE_ME with rumaq_app's password
    sudoedit /etc/rumaq-app/migrate.env    # replace CHANGE_ME with rumaq_migrator's password
    sudoedit /etc/rumaq-app/worker.env     # RUMAQ_LOG_LEVEL only: check it, change nothing
    sudo grep -c CHANGE_ME /etc/rumaq-app/*.env
    # 0 for each of the three files
    sudo stat -c '%U:%G %a %n' /etc/rumaq-app /etc/rumaq-app/*.env
    # root:root 750 for the directory; root:root 600 for each file

**6. Prove it.** The v2 unit lines below hold only after a pass has followed § 12's
first dispatch (the self-apply timer ticks :00/:15/:30/:45 — wait for it); before that
they read `failed`/`inactive`, `ss` counts 0, and the doctor reports the v2 units by design.

    sudo -u postgres psql -X -d rumaq -c '\dx'
    # vector 0.8.0 and pg_trgm 1.6
    sudo -u postgres psql -X -Atc "SELECT nspname, pg_get_userbyid(nspowner) FROM pg_namespace WHERE nspname IN ('app', 'private') ORDER BY 1"
    # app|rumaq_migrator   then   private|rumaq_migrator
    sudo -u postgres psql -X -Atc "SELECT rolname, rolsuper, rolbypassrls FROM pg_roles WHERE rolname LIKE 'rumaq\_%' ORDER BY 1"
    # three lines: rumaq_app|f|f, rumaq_migrator|f|f, rumaq_readonly|f|f
    psql -X -W -h 127.0.0.1 -U rumaq_migrator -d rumaq -c 'SELECT current_user'
    psql -X -W -h 127.0.0.1 -U rumaq_app -d rumaq -c 'SELECT current_user'
    psql -X -W -h 127.0.0.1 -U rumaq_readonly -d rumaq -c 'SELECT current_user'
    # each prompts for a password without echoing it and prints its role name
    sudo -u postgres psql -X -Atc "SELECT bool_or(has_database_privilege(r, 'kajianq', 'CONNECT')) FROM unnest(ARRAY['rumaq_migrator', 'rumaq_app', 'rumaq_readonly']) r"
    # f = the three v2 roles cannot reach KajianQ's database. A t here is
    # PostgreSQL's default PUBLIC CONNECT on a new database — no schema or
    # table privilege follows — and is reported, not silently accepted.
    systemctl is-enabled rumaq-web-api.service rumaq-worker.service rumaq-migrate.service
    # enabled, enabled, static   (static: nothing can ever enable it)
    systemctl is-active rumaq-web-api.service rumaq-worker.service rumaq-migrate.service
    # active, active, inactive (migrate runs only as their dependency)
    sudo systemd-analyze verify rumaq-web-api.service rumaq-worker.service rumaq-migrate.service
    # no output naming these units; unrelated warnings may appear
    ss -ltn | grep -c ':8095 '
    # 1: the v2 API listens on the loopback port
    systemctl is-enabled rumaq-scraper.timer rumaq-scraper-agent.service
    # disabled, disabled
    bash /srv/vps-ops/doctor.sh && echo doctor-ok
    # doctor-ok

A refused login (`password authentication failed`): set that role's password
again (step 3). Post this step's output on RumaQ#763; it contains no secret.

## 11. Troubleshooting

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
| `is not root-owned` / `is writable by a non-root` | the checkout's ownership drifted | `sudo chown -R root:root /var/lib/vps/repo && sudo chmod -R go-w /var/lib/vps/repo` |
| `refusing to arm vps-apply.timer` | no branch-protection decision was recorded | choose an option in § 0; re-run bootstrap with `--accept-unprotected` for option 3 |

## 12. The rumaq-app deploy identity and the first v2 dispatch

After the deploy-contract pull request is applied (`sudo /usr/local/sbin/vps-apply --status` names it), create the
identity without re-running the one-time steps, append the repository key, and re-run § 9's one-key-one-account proof:

    sudo git -C /var/lib/vps/repo fetch origin && sudo git -C /var/lib/vps/repo reset --hard origin/main
    sudo /var/lib/vps/repo/bin/bootstrap --identity rumaq-app-deploy
    # expected: one "deploy identity rumaq-app-deploy: app rumaq-app,
    # authorized_keys /home/rumaq-app-deploy/.ssh/authorized_keys" line, nothing else
    sudo -u rumaq-app-deploy tee -a /home/rumaq-app-deploy/.ssh/authorized_keys < rumaq-app-deploy_ed25519.pub

`sudo -l -U rumaq-app-deploy` lists exactly the six `vps-deploy rumaq-app` lines and nothing else — no diagnostics
([ACCESS](../docs/ACCESS.md)); § 9's fingerprint loop prints `OK` only when every key is in exactly one account. The
first dispatch, its repeat and the rollback rehearsal are the owner's manual steps on ahaqqu/RumaQ#763 (artifact
`/srv/vps-incoming/rumaq-app.tar.gz`, health gate `rumaq-app-selfcheck.service`'s loopback `/readyz` body compare); a
rollback past a real migration (Wave E) revisits that expected-body rule with V4 first.
