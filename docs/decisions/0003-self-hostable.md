# 0003: Others run their own copy of Nightshift

- **Status:** accepted on 2026-11-23 (D-11 in `docs/PLAN.md` section 11), recorded on 2026-12-14 with the first Phase 1 code.
- **Details:** `docs/design/host-ops.md`, "Server-side state". This record is a summary; that section owns the facts.

## Context

Nightshift was planned for my own server and my own projects. I'd like other people to be able to use it for theirs. Building that in now costs little, because the services and host scripts are only starting.

## Options

1. **Personal only.** My names, paths and accounts can sit in the code.
2. **Each person runs their own copy on their own server,** with one owner per install.
3. **One server hosts other people's projects** (multi-tenant). That's a different system: accounts, isolation between tenants, and quotas.

## Decision

Option 2.

## Consequences

- **Every site-specific value comes from config under `/etc/nightshift/`,** with a tracked `.example` file next to the code that reads it. That covers the domain, accounts, webhook and ping names, the signer identity, the LAN range, hardware limits, users and paths. `host.conf` and `lan.conf` are the first two.
- **No names, hostnames or personal paths are hard-coded** in scripts, units, compose files or services. First-person wording stays in the docs and the log.
- **Config is data, not code:** host scripts read it with `host/lib/conf.sh`, which never runs the file and checks every value against a pattern.
- **Later, after Dec 13:** an install guide for a new owner, and a license.
- **Not part of an install:** the Claude Code setup that governs developing Nightshift (`CLAUDE.md`, `.githooks/`, `.claude/settings.json`).
- **My own setup still comes first** for the course's deadlines, so installability doesn't go beyond the config rule for now.
