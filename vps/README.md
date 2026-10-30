# vps/ — the applier's own installed files

`manifest` declares `/usr/local/sbin/vps-apply`, `vps-apply.service` and
`vps-apply.timer`, so a merged edit to the wrapper or schedule reaches the box
on the next timer pass. The applier code itself (`bin/apply`, `bin/lib.sh`) is
read from the checkout at unit start, so a merged edit takes effect on the next
pass.

`bin/bootstrap` still installs the wrapper and unit once, because systemd needs
them before the first apply can run through the unit; everything after that is
the applier's job. The timer is armed by the manifest's `enable_now` row, and
`bin/bootstrap` refuses to arm it unless it recorded a branch-protection
decision (`enforced`, or `accepted-unprotected` with `--accept-unprotected`).
The wrapper also refuses a checkout that is not root-owned or is
group/world-writable, because it runs repository code as root.

Read: [README](../README.md), [APPLIER](../docs/APPLIER.md),
[BOOTSTRAP](../runbook/BOOTSTRAP.md) § 3–4.
