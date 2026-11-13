# vps — host configuration, deployed by merged pull request

The single home for the shared box's configuration: each project's nginx site,
systemd units and timers, log rotation, database posture, privilege grants,
deploy contract and env templates. One directory per project, plus `host/` and
`ops/` for shared files and `vps/` for the applier itself.

A root-owned applier fetches this repository's `main` on a 15-minute timer,
validates the checkout, and installs the declared files as one transaction. A
merged pull request is the deploy: after the one-time bootstrap there is no
`sudo` step between an approved change and the live host.

## Status

- The applier is installed and `vps-apply.timer` is armed; the checkout is
  `/var/lib/vps/repo`.
- The host configuration for homepage, gunbatte, RumaQ and KajianQ is installed
  from here; their deploys upload as `homepage-deploy`, `gunbatte-deploy`,
  `rumaq-deploy` and `kajianq-deploy` and run `vps-deploy <app>`.
- `/srv/vps-ops` and `/srv/vps-ops/doctor.sh` are `root:root 755`; certbot owns
  the certificates for the homepage and gunbatte site files.

## Projects

| Project | Repository | Host directory | Runs on the box |
| --- | --- | --- | --- |
| KajianQ | [ahaqqu/KajianQ](https://github.com/ahaqqu/KajianQ) | `kajianq/` | API, PWA, Postgres, cron and backup timers |
| homepage | [ahaqqu/homepage](https://github.com/ahaqqu/homepage) | `homepage/` | static ahaqqu.com |
| gunbatte | [ahaqqu/gunbatte](https://github.com/ahaqqu/gunbatte) | `gunbatte/` | game service and marketing site |
| RumaQ | [ahaqqu/RumaQ](https://github.com/ahaqqu/RumaQ) | `rumaq/` | nightly price scrape and Scrape Now agent |
| DokumenQ | [ahaqqu/DokumenQ](https://github.com/ahaqqu/DokumenQ) | `dokumenq/` | file service (signed URLs) behind nginx |
| AutQ | [ahaqqu/AutQ](https://github.com/ahaqqu/AutQ) | `autq/`, `autq-staging/` | central OIDC IdP: production and staging instances |
| shared | — | `host/`, `ops/`, `vps/` | nginx log rotation, doctor, applier and deploy helper |

## Layout

| Path | What it is |
| --- | --- |
| `kajianq/`, `homepage/`, `gunbatte/`, `rumaq/`, `autq/` | one project's host files and its `manifest` (the whole contract) |
| `host/` | files more than one project depends on |
| `ops/` | the shared `doctor.sh`, installed at `/srv/vps-ops/doctor.sh` |
| `vps/` | the applier wrapper/unit/timer, `vps-deploy`, the deploy identities, and the contract's shared directories |
| `bin/` | `apply` (applier), `bootstrap` (one-time install), `plan` (rendered diff), `check-secrets` |
| `docs/` | [APPLIER](docs/APPLIER.md), [ACCESS](docs/ACCESS.md), [DEPLOY](docs/DEPLOY.md), [RESOURCES](docs/RESOURCES.md) |
| `runbook/BOOTSTRAP.md` | one-time bootstrap, verification and rollback drill |
| `tests/` | applier and helper suites, docs and secret gates, container validators |
| `CODEOWNERS` | review routing, one route per project directory |

## How a change reaches the box

1. Open a branch; change the file and, if the destination, owner or mode
   changes, its manifest row.
2. CI validates: shellcheck, the applier suite, real `systemd-analyze`,
   `visudo`, `logrotate` and `nginx -t`, a secret scan, and a rendered plan/diff
   on the pull request.
3. Review the route `CODEOWNERS` assigns to the touched directory, then merge.
4. The timer fetches, re-renders, re-validates and installs the difference as
   one transaction. An unchanged branch is a no-op pass.

## Docs

- [`docs/APPLIER.md`](docs/APPLIER.md) — entry points, root-checkout guard,
  manifest grammar and kinds, validators, transactions, CI gates.
- [`docs/ACCESS.md`](docs/ACCESS.md) — identities, keys, exact grants,
  branch-protection risk and the security boundary.
- [`docs/DEPLOY.md`](docs/DEPLOY.md) — the one app-deploy contract and its
  per-app values.
- [`docs/RESOURCES.md`](docs/RESOURCES.md) — box facts, inventory, DNS, shared
  packages and root-only env files.
- [`runbook/BOOTSTRAP.md`](runbook/BOOTSTRAP.md) — bootstrap, verification,
  rollback drill, key switch and troubleshooting.
- [`AGENTS.md`](AGENTS.md) — rules for agents and contributors.

## Security boundary

Merge rights here equal root on the box: the applier installs whatever the
branch declares, including units and sudoers. Review is the load-bearing
control; validation and rollback bound accidents, not a malicious merge. Branch
protection is unavailable on the current private-repository plan and is an
accepted risk recorded in `/var/lib/vps/protection` — the applier refuses to arm
without that decision. Read [`docs/ACCESS.md`](docs/ACCESS.md) before granting
write access.

## Secrets

Real values live in root-only files outside this repository, such as
`/etc/rumaq/scraper.env`; the full list, with the path each project's units
read, is the env table in [`docs/RESOURCES.md`](docs/RESOURCES.md).
`env/*.example` files hold placeholders only, and CI runs `bin/check-secrets`.
