# Nightshift

A self-hosted home lab on a spare ThinkPad, with an AI on-call engineer.

Nightshift is designed to turn a spare ThinkPad T480s into a small production server. It hosts my own projects on the public web, each at its own URL through Cloudflare Tunnel with no open router ports, and deploys them automatically by image digest when I push to GitHub, with strict checks on what a deploy may do. It monitors everything around the clock, including the monitoring itself. When an alert fires, an AI on-call agent investigates with read-only tools and posts a likely cause and a proposed fix to Discord, and every morning it writes a handoff about the night before and what needs me. It survives power outages and reboots cleanly, and comes back on its own.

**The 98-second demo:** a real alert from the server, and the on-call agent at work ([file](demo/nightshift-demo.mp4), [how it's made](demo/README.md)).

https://github.com/user-attachments/assets/ae0ac3ad-cb7a-4137-9a1f-41a3039e8d7d

## Status (2026-12-16)

Most of what's described above isn't running yet.

- **Built:** the plan and design docs (reviewed three times), the decision records, the runbooks, the tested git hooks, signed releases, and the server itself: reinstalled, hardened, updated only from signed releases, and running Docker behind a firewall that keeps containers off the home network ([LOG.md](LOG.md), entries 5 and 7 to 9).
- **Running on the server:** Prometheus, Alertmanager and Grafana, watching the server itself. Unplug its charger and an alert reaches Discord about a minute later; plug it back in and the all-clear follows ([stacks/monitoring/](stacks/monitoring/README.md), [LOG.md](LOG.md), entries 11 and 12).
- **Built, and running on my PC only:** the on-call agent. It takes a saved, synthetic alert, investigates with read-only tools and posts a checked diagnosis to Discord. It got 12 of 12 runs right over four scenarios, one of them with planted instructions in the logs ([oncall/](oncall/README.md), [results](evals/results/)).
- **Not built yet:** the deploy service, the public tunnel and the hosted apps, backups, and the agent's connection to real metrics and logs.
- **Next:** connect the agent to the server's real alerts, then the open Phase 1 items.

The order of the remaining work is in [PLAN section 9](docs/PLAN.md#9-schedule-and-priorities), and each step so far is in [LOG.md](LOG.md).

## Architecture

<!-- Copied from docs/PLAN.md section 4. Update both together. -->

```
GitHub push ─► GitHub Actions builds the image (:sha-<git>, moves :main) ─► GHCR (public)
                                                   │  the laptop PULLS; nothing pushes in
                                                   ▼
   deploy service ─ polls :main via the Docker API ─► checks image + compose file ─► up by DIGEST ─► health check
   (the ONLY service that writes to Docker; no internet)      saves the validated file as "what runs"
                                                   │
             my apps ◄─────────────────────────────┘   (internal networks only: no internet, no LAN, no each other)
               │ metrics, logs
         Prometheus + Loki ─► Alertmanager ─► Discord (raw alerts)
                 │                 │
                 │                 ├─► Watchdog every minute ─► Healthchecks.io (emails me if it stops)
                 │                 ▼ webhook (shared secret)
                 │          AI on-call agent ── read-only tools ──► metrics, logs, container list, deploys, diffs
                 │                 │
                 │                 ▼ (posts with a Discord webhook; it can't approve or change anything)
                 │     Discord: "Likely cause: … Proposed fix: roll back <app>?"
                 │
                 └── (Moonshot) executor owns the Discord bot ─► Approve ─► deploy API
```

## More

- [docs/PLAN.md](docs/PLAN.md): the plan, the schedule and the decisions.
- [docs/design/](docs/design/): how each part works.
- [docs/decisions/](docs/decisions/): decision records.
- [LOG.md](LOG.md): the build log.
