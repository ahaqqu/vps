# vps/ — the applier's own installed files

The wrapper the timer runs (`vps/bin/vps-apply`), the applier's unit and its timer
are declared in `manifest` like any project's files. A pull request that edits
the schedule, a hardening option or the wrapper is therefore applied by the
applier on the next pass — not stranded in the repository until someone
remembers to re-run the bootstrap.

The applier code itself (`bin/apply`, `bin/lib.sh`) is read from the checkout
when the unit starts, so a merged edit to it takes effect on the next pass by
construction; the installed wrapper and units are the files that had no
convergence path before.

## Bootstrap boundary

`bin/bootstrap` still installs the wrapper and the unit once, because systemd
needs them before the first apply can run through the unit. Everything after
that — including any later edit to these three files — is the applier's job.
The timer is enabled by this manifest's `enable_now` row, and the applier
refuses to arm it unless `bin/bootstrap` recorded a branch-protection decision
(`enforced`, or `accepted-unprotected` after the operator passed
`--accept-unprotected`). The wrapper also refuses a checkout that is not
root-owned or is group/world-writable, because it runs repository code as root.
See `README.md` § Security boundary and `runbook/BOOTSTRAP.md` § 3.
