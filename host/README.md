# host/ — configuration shared by more than one project

Files here belong to the host, not one project: box-wide nginx settings, a
shared systemd drop-in, a firewall or sysctl file. This directory and `ops/`
are the only ones allowed to declare a destination whose basename does not
carry the project name; that exemption is why changes here need the owner's
review in `CODEOWNERS`.

`host/manifest` uses the same directives as every project manifest; the
field-by-field grammar is in [APPLIER](../docs/APPLIER.md), and the current
contents are the box-level nginx log rotation shared by homepage and gunbatte.

Read: [README](../README.md), [RESOURCES](../docs/RESOURCES.md).
