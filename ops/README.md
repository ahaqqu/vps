# ops/ — the shared operational surface

`/srv/vps-ops` and its canonical `doctor.sh`: a read-only sweep of nginx,
`sites-enabled/` hygiene, failed units, certificates, public DNS, disk and
expected listeners. The applier installs it; no vendored copies, so the sweep
cannot drift between apps.

The directory is `ahaqqu:kajianq-deploy 2775` and the file
`kajianq-deploy:kajianq-deploy 0755`, the current posture recorded in the
manifest. The file is world-readable and executable because every deploy
identity runs it unprivileged. The target posture is root-owned: [DEPLOY § `/srv/vps-ops`](../docs/DEPLOY.md#srv-vps-ops)
carries the two-row change and its `stat` check.

Read: [README](../README.md), [DEPLOY](../docs/DEPLOY.md),
[RESOURCES](../docs/RESOURCES.md) (DNS table).
