# kajianq/ — KajianQ's host configuration

Everything the box needs to serve KajianQ that is **not** application code: the
nginx site, the service units and timers, log rotation, the Postgres posture,
journald retention, the deploy identity's sudoers grant, the backup start
marker, and the environment templates for the files that stay root-only on the
box.

`manifest` is the whole contract. The root applier reads it and nothing else:
which file goes where, who owns it, what mode it gets, how it renders and which
validator gates it. Adding an artifact is a manifest row plus the file; the
applier does not need a code change for a new unit or a new site in this
project's namespace.

## What is not here

- **Secrets.** `env/` holds `*.example` templates with placeholder values only.
  The real files are root-owned on the box (`/etc/kajianq/*.env`) and never
  enter git. `bin/check-secrets` fails CI if a secret-shaped file or value is
  committed.
- **Application code and the deploy path.** The API/Web bundles, the backup
  scripts, and `deploy.sh` still ship from the KajianQ repository; the deploy
  path is unchanged by this repository. `env/deploy.env.example` is here
  because its values describe this host, not because the applier runs it.

## Migration fidelity (phase 1)

These files are byte-identical to the ones in KajianQ's `provision/vps/` at the
moment of migration, including their provenance comments. That is deliberate:
KajianQ's deploy still compares the installed files against its own copies, so
a comment-level difference would redden every deploy before the switchover. The
provenance comments name the old path until the switchover retires it in one
pass; do not "fix" them here without doing that pass.

The applier's first pass over an unchanged box writes nothing: an artifact whose
bytes, owner and mode already match is `unchanged`, which keeps the recorded
mtimes that KajianQ's deploy reads as "this definition changed".

## Changing something here

1. Branch, edit the file and, if the destination or mode changes, the manifest
   row. One logical change per pull request.
2. `bin/plan --repo . --base origin/main` shows the rendered diff a reviewer
   will get. CI also renders the site and runs `nginx -t` in a container and
   `systemd-analyze verify` on the units.
3. Merge is the deploy: the timer on the box picks the protected branch up
   within its interval and applies it as one transaction, rolling back on
   failure. There is no `apply.sh` to run by hand.

A destination outside this project's basename namespace is refused by the
applier; shared files belong in `host/`.
