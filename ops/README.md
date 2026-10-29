# ops/ — the shared operational surface

One directory, `/srv/vps-ops`, that every app's post-deploy gate runs from and
no app writes. It holds the canonical `doctor.sh`: a read-only sweep of the
shared machinery (nginx config, `sites-enabled/` hygiene, failed units,
certificates, disk, expected listeners). The applier installs it root-owned;
there are no vendored copies and no fetch from a private repository, so the
sweep cannot drift between apps.

The file is world-readable and executable because every deploy identity runs it
unprivileged. **Never put a secret in it.**

`docs/DEPLOY.md` describes how a deploy runs the sweep; `docs/RESOURCES.md` is
the inventory it checks against.
