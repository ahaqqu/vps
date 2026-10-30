# ops/ — the shared operational surface

One directory, `/srv/vps-ops`, that every app's post-deploy gate runs from. It
holds the canonical `doctor.sh`: a read-only sweep of the shared machinery
(nginx config, `sites-enabled/` hygiene, failed units, certificates, public
DNS, disk, expected listeners). The applier installs it; there are no vendored
copies and no fetch from a private repository, so the sweep cannot drift
between apps.

In phase 2 the directory stays `ahaqqu:kajianq-deploy 2775` and the file
`kajianq-deploy:kajianq-deploy 0755`, because homepage's deploy still publishes
its own copy after the site rsync. The applier converges the canonical bytes,
but the publisher can replace them until the phase-3 cutover removes that step
and flips both to `root:root 0755` — the exact order is in `docs/DEPLOY.md`
§ `/srv/vps-ops`. Do not run `homepage deploy.sh --bootstrap` after that flip.

The file is world-readable and executable because every deploy identity runs it
unprivileged. **Never put a secret in it.**

`docs/DEPLOY.md` describes how a deploy runs the sweep; `docs/RESOURCES.md` is
the inventory (including the DNS zone table) it checks against.
