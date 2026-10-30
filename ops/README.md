# ops/ — the shared operational surface

`/srv/vps-ops` and its canonical `doctor.sh`: a read-only sweep of nginx,
`sites-enabled/` hygiene, failed units, certificates, public DNS, disk and
expected listeners. The applier installs it; no vendored copies, so the sweep
cannot drift between apps.

The directory and file are `root:root 755`, the posture `ops/manifest`
records: only the applier writes them, and the KajianQ, RumaQ and gunbatte
deploy identities read and execute the file unprivileged.
[DEPLOY § `/srv/vps-ops`](../docs/DEPLOY.md#srv-vps-ops) carries the rows and the
`stat` check.

Read: [README](../README.md), [DEPLOY](../docs/DEPLOY.md),
[RESOURCES](../docs/RESOURCES.md) (DNS table).
