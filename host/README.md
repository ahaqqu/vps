# host/ — configuration shared by more than one project

Files in this directory belong to the host itself, not to a single project: the
box-wide nginx settings, a shared systemd drop-in, a firewall or sysctl file —
anything a second project would also depend on.

Only this directory may declare a destination that does not carry its own name
in the basename. That exemption is the applier's one namespace hole, which is
why changes here need the owner's review in `CODEOWNERS`.

## Format

`host/manifest` uses the same directives as every other project manifest; see
the comment block at the top of `kajianq/manifest` for the field-by-field
format. Phase 1 migrates KajianQ's configuration only, so this manifest carries
the project declaration and no artifacts yet: a shared file arrives with the
project that first needs it, in its own reviewed pull request.
