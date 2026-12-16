# Build Log

A running record of what I asked the chat AI for and what changed.

**Chat AI used:** Claude, in Claude Code inside VS Code, and in the Claude app.

---

## 1. Scaffold (Claude Code, 2026-11-15)

**Asked:**

Read the plan and the design documents and show a plan before writing any file. Then set up the repository:
- the line-ending rules, an example env file, the Claude Code settings, and three git hooks, written as POSIX sh so Git for Windows can run them;
- a short CLAUDE.md;
- the folder skeleton;
- a new README;
- a draft decision record on dropping disk encryption;
- the first log entry, in a build log like the ones in my other projects.

Nothing was to be committed or installed, and the server was not to be touched. Along the way I chose, from the options offered:
- one log instead of two;
- a second decision record, for the deploy model;
- that Claude Code may commit on feature branches and `develop`, while pushes stay mine;
- a stricter permission profile;
- a pre-push check of every outgoing commit, not only of `main`.

**What came back / what changed:**

- The plan was shown and approved before any file was written, and adjusted with the choices above.
- `.gitattributes` stores text with LF endings and keeps the shell scripts and hooks LF. `.gitignore` keeps its `private/` line and now also covers `.env.*`, key and certificate files, dumps and editor folders. `.env.example` sets the rule that secrets are files on the server, never environment values.
- `.claude/settings.json`:
  - turns off AI attribution and the bypass mode;
  - denies every push, anything that touches `main`, skipped hooks, forced adds, `git clean`, `gh auth`, and reading `.env` files or `secrets/`;
  - asks before `ssh`, `gh`, installing packages, discarding work, reading `private/`, and editing the guard files;
  - writes every shell rule for both Bash and PowerShell.
- The git hooks, turned on with `git config core.hooksPath .githooks`:
  - `commit-msg` refuses AI attribution.
  - `pre-commit` refuses paths that must never be committed, in any letter case and under any folder, even when force-added, then scans the staged changes with gitleaks.
  - `pre-push` checks every outgoing commit on every branch the same way. A push to `main` also needs a good signature on every first-parent commit after a baseline, which stays empty until signing is set up.
- `.githooks/test.sh` tests the hooks in throwaway repositories, with real signed and unsigned commits and a stand-in for gitleaks.
- `CLAUDE.md` holds the context, the stack, the structure, the branch rules, the public repo hygiene rules and what is enforced, and points to `docs/PLAN.md` and `docs/design/`.
- Every folder from the plan's tree exists, each with a one-line README.
- `README.md` has the goal and the architecture diagram.
- `docs/decisions/` holds `0001-deploy-model.md` and `0002-disk-encryption.md`, drafted from the design documents.
- The plan, the reinstall runbook and the deploy design now point to `LOG.md` and the decision records, and the plan's list of what is enforced matches the new files.
- The hooks pass 109 tests. Each of 48 protections was broken on purpose, one at a time, and the tests caught every one.
- Reviews of the tests and the code led to more tests, to key and certificate files being refused as well, and to corrected wording in CLAUDE.md and the deploy decision record.

**Next:**

- Turn the hooks on, commit, release to `main`, and submit the portfolio card (Nov 15).
- Phase 0 continues: signing, then the accounts and their lead times.

---

## 2. Week 2 re-plan and the theft runbooks (Claude Code, 2026-11-22)

**Asked:**

At the end of the project's second week, and running behind, I asked for a briefing on where things stood and a game plan, before any work started. Then, before the evening's submission, I asked for:
- the plan updated to match;
- this log entry;
- the two runbooks the plan needs before the first token goes on the server.

From the options offered, I chose the runbooks for tonight and, for the week, a short finish to the scaffold's review before the Phase 1 work.

**What came back / what changed:**

- **The briefing:**
  - The scaffold from entry 1 was released on 2026-11-15, and the card was submitted that day.
  - No Phase 1 work happened this week, in the repo or on the server. That puts the project about one phase behind, 21 days before the due date.
- **The game plan** splits the work by who's needed. I reinstall the server and set up signing and the accounts. At the same time, Claude Code builds the Phase 1 scripts, units, policy and deploy service on Windows.
- **`docs/PLAN.md`:**
  - Phase 0's finished items are ticked, with the date each done condition was met. The test secret push, signing and the accounts stay open.
  - Phase 1 now runs into Nov 23–29.
  - The status line and section 2 match.
- **`docs/runbooks/laptop-stolen.md`:** an inventory with a revoke row for every secret, and twelve revocation steps in order, each with a check, plus a practice run.
- **`docs/runbooks/workstation-compromised.md`:**
  - cut the workstation off at the server console;
  - audit `main` and the running apps;
  - rotate the account sessions;
  - make new keys on a clean machine.
- **`docs/design/host-ops.md`** now points to the runbooks for the steps, so each step has one home.

**Next:**

- Practise one revocation from `laptop-stolen.md`.
- Reinstall the server, then set up signing and the accounts. The backup drive and the domain come first, because they take time to arrive.
- Claude Code: finish the scaffold's review, then the Phase 1 repo work, starting with `host/setup/`.

## 3. Hook hardening after the scaffold review (Claude Code, 2026-11-23 to 2026-11-25)

**Asked:**

After the scaffold's review, I asked Claude Code to fix its high-severity finding in the git hooks before starting Phase 1, and to fold the medium findings into the same piece. I asked for independent reviews of the result until a round found nothing high or medium, with every fix tested and every protection broken on purpose to prove a test notices. After the fourth round, I chose to fix that round's findings and move on. Along the way I decided that changes to the hooks are mine to commit. I also asked for a note in the plan about an idea for after the course.

**What came back / what changed:**

- **`.githooks/real-history.sh`** (new), used by both hooks. They and gitleaks read the objects git really commits and pushes, and a repository with replace refs or grafts is refused.
- **`pre-push`:**
  - outgoing commits are worked out from what the remote holds, asked with `git ls-remote` at push time;
  - a ref that isn't a commit, or a tag of one, is refused, and so is a shallow clone;
  - a pushed annotated tag's message, and those of the tags it points at, go through the attribution check;
  - the signed baseline is read from `main`, the remote's first, never from the working tree;
  - messages are read as UTF-8, and the programs that verify signatures are pinned;
  - every step of the path and signature checks is checked for failure, so a failing tool can't pass for a clean result.
- **`pre-merge-commit`** (new) runs the pre-commit checks on merges. Both hooks run from the top of the working tree.
- **`test.sh`:** 256 tests, each in a throwaway repository with its own bare remote and its own GnuPG home. They include:
  - fake signing programs that vouch for anything, each with a control showing it would fool git if nothing were pinned;
  - a failure at each git step, and at each tool the checks rely on;
  - edits to never-commit files that are already tracked, also through `git commit -a` and `git commit -- <path>`;
  - a baseline deleted or emptied by an unsigned commit, and one read from a `main` other than the checkout;
  - a check that the hooks, and the files they read, are tracked. A setup step that fails stops the run.
- **Verification:**
  - every protection was broken on purpose, one at a time, and a test caught each break; where a first run missed one, a test was added and the rerun caught it;
  - four rounds of independent security and test review, with every high and medium finding in the hooks fixed with a test.
- **Docs and settings:** `.claude/settings.json` denies `git replace` and pointing a symbolic ref at `main`. `CLAUDE.md` says changes to `.githooks/` are mine to commit. `PLAN.md` §7 and §10, and `.githooks/README.md`, describe the new behaviour.
- **`PLAN.md`:** the Nov 22 submission is ticked, and a later idea is noted: a pixel-art GUI that shows and manages the agents, a Moonshot follow-up after Dec 13.

**Next:**

- I commit this piece, since it changes the hooks, then merge `feature/hook-hardening` into `develop`.
- Phase 1, starting with `host/setup/`. I decided nightshift should be installable by others, each running their own copy, so every site-specific value is read from config from the start. That decision goes into PLAN §1 and §11 first.

## 4. Data and backups ignored only at the top of the repo (Claude Code, 2026-11-29)

**Asked:**

After committing entry 3's piece and merging it into `develop`, I asked Claude Code to make the `.gitignore` rules for data and backups apply only at the top of the repo, a change I had decided on earlier, so that the evals' synthetic scenarios can be committed when they arrive.

**What came back / what changed:**

- **`.gitignore`:** `data/` and `backups/` became `/data/` and `/backups/`, and `*.dump` is still ignored everywhere. Before, a folder named `data` or `backups` at any depth was ignored, so files put in one would never have been committed.
- **`PLAN.md` §7:** the tree line for `.gitignore` matches.
- **Verification:**
  - `git check-ignore` on 12 paths, before and after the change: the four nested folders were ignored before and are not now, while the top-level folders, dumps, `private/` and `secrets/` are still ignored;
  - `sh .githooks/test.sh`: 256 passed;
  - an independent review found no problems, and nothing in the repo relied on the old patterns.

**Next:**

- Phase 1, starting with `host/setup/`, after recording the self-hostable decision in PLAN §1 and §11.

## 5. Server reinstall (Claude app, 2026-12-11)

**Asked:**

I asked Claude, in the Claude app with access to this repo, to walk me through `docs/runbooks/reinstall-server.md` from the top, saying at each step whether it happens on Windows or on the ThinkPad, and to answer my questions on the way. At the end I asked for this entry and the doc updates below, for me to review and commit.

**What came back / what changed:**

- **Before the wipe:** the Thunderbolt controller was on NVM 14, below Lenovo's minimum of 20 for the T480s, where older firmware can stop USB-C charging. Debian 13's fwupd failed with a version-format error. The trixie-backports fwupd, with Thunderbolt BIOS Assist Mode disabled, updated it to 20.00.
- **The install:**
  - Debian 13.8 netinst, checked against `SHA512SUMS` and written in DD mode;
  - headless, with only "SSH server" and "standard system utilities";
  - unencrypted LVM: root 284.8 GB and swap 15.2 GB, 300 GB in all, with about 600 GiB free in `nightshift-vg` and a 1 GB `/boot`;
  - the root account locked, and my user with sudo.
- **Secure Boot:** on. The 2023 certificate was missing at first, so the shim packages were held before the first upgrade.
- **Emergency console:** the `SYSTEMD_SULOGIN_FORCE` drop-ins are in place, and `systemd.unit=emergency.target` from GRUB gives a root shell.
- **SSH:**
  - a dedicated, passphrase-protected key from Windows, kept out of ssh-agent;
  - the host key's fingerprint checked on the first connection;
  - key logins only, for my user only. Password and root logins are refused.
- **Address:** reserved on the router for the server's wired port.
- **Firmware, through fwupd by hand:**
  - BIOS 1.62, and a dbx update that revokes the boot loader behind CVE-2024-7344;
  - after Restore Factory Keys and re-applying dbx, the db holds "Microsoft UEFI CA 2023". The shim hold was removed, the system upgraded, and Secure Boot is still enabled after a reboot. D-10 isn't needed.
- **BIOS:** supervisor password, Power On with AC Attach, Secure Boot, VT-d, and Thunderbolt BIOS Assist Mode off; then, at the end, Boot Order Lock, the F12 menu off, and bottom cover tamper detection.
- **Docs:**
  - the runbook: the Thunderbolt firmware check and the backports fwupd in step 9, the Assist Mode setting, the lid warning, the `SHA512SUMS` file name, a warning about the desktop task, a one-line way to write the SSH config, the Restore Factory Keys caution, and corrected volume sizes;
  - `host-ops.md`: the Thunderbolt firmware, the Assist Mode setting, and LVFS carrying T480s BIOS updates;
  - `PLAN.md`: the reinstall and D-10 ticked.

**Next:**

- Phase 1 `host/setup/` basics on the server, starting with logind so the lid can close, then ufw, unattended-upgrades, TLP, a static IP matching the reservation, and the rest.
- Signing and the accounts.

## 6. Course wrap-up (Claude Code, 2026-12-13)

**Asked:**

On the night of the course's final submission, I asked Claude Code to bring the README, the plan and this log up to date. It was docs only, with a plan shown before any file was written. The README was to keep its description of what Nightshift is meant to do, but say plainly that most of it isn't running yet. The plan was to gain the second deliverable, a demo video due Dec 16, and a short demo slice to build first for it. From the options offered, I chose to fold the slice's dependencies on signing and the LAN block into its list, and I confirmed the Nov 29 and Dec 6 submissions so they could be ticked. When gitleaks then stopped the release merge, I also asked for the flagged value in a hook test to be fixed without an allowlist, the one change outside the docs.

**What came back / what changed:**

- **Where the project stands on Dec 13:**
  - **Built over the course:**
    - the plan and nine design documents, reviewed three times;
    - two decision records, on the deploy model and on dropping disk encryption;
    - three runbooks: reinstalling the server, a stolen laptop, and a compromised workstation;
    - the git hooks and their test suite (entries 1 and 3);
    - the reinstalled, hardened server (entry 5).
  - **Not built yet:** the services. No Nightshift service runs on the server. Phase 1 stopped after the reinstall, and nothing from Phases 2 to 4 is built.
- **Signing (Phase 0) is still open.** `.githooks/signed-baseline` is empty, so `pre-push` only warns about unsigned commits on `main`. Tonight's `develop` → `main` release goes out unsigned, as the scaffold release did on 2026-11-15.
- **`README.md`:** the intro now says Nightshift is designed to do what it describes. A "Status (2026-12-13)" section under it lists what's built, what isn't, and what's in progress for Dec 16, with links to PLAN section 9 and this log.
- **`docs/PLAN.md`:**
  - the status line and the date;
  - section 2: the demo video, its own Canvas assignment, due Wed Dec 16. It runs 60–120 seconds, checked with `ffprobe`, and has captions or on-screen text. It's made by a script in `demo/`, committed as an `.mp4` and linked from the Artifact 5 card, and the screenshot rule applies to every frame;
  - section 9:
    - a note that the course ends today, and that the open items continue in the existing priority order;
    - a "Demo slice (Dec 14–16)" list at the top. Signing comes before the server's second update, because `nightshift-update` installs only signed releases, and the LAN block goes in with Docker, which won't start without it;
    - the Nov 29 and Dec 6 submissions and the final log entry ticked. The final card and Canvas stay open until they're submitted.
- **Checked:** the diff against the public repo hygiene rules, before committing.
- **The release scan:** the first run of a real gitleaks (8.30.1) over the hook work stopped tonight's release merge on a made-up GPG key ID in a hook test. The test's fake signing program ignores that value, so it's now `FAKEKEYID`, which gitleaks passes. Nothing was allowlisted.

**Next:**

- The demo slice for Dec 16, in order:
  - signing, the `host/setup/` basics and `nightshift-update`, then the LAN block and Docker;
  - a monitoring mini-stack with one real alert;
  - the on-call agent on Windows against synthetic alerts, posting to Discord;
  - the server's Alertmanager reaching the agent, as a stretch;
  - the video.
- Then the "After Dec 13" order in PLAN section 9, starting with the open Floor and Target items.

## 7. Signing (Claude Code, 2026-12-14)

**Asked:**

I confirmed that the final card and the Canvas submission went in on Dec 13, and asked Claude Code to start the demo slice with signing (PLAN section 9, Phase 0). The key and its passphrase were mine to create. Claude Code prepared the commands, the baseline and the docs, and checked the release before I made it.

**What came back / what changed:**

- **The signing key:** a dedicated ed25519 key, `nightshift_signing`, with a passphrase, kept out of ssh-agent, so every signature asks for the passphrase.
- **Git config in this repo:** `gpg.format ssh`, the public key as `user.signingkey`, `commit.gpgsign false`, and an allowed signers file with one line: my commit email, `namespaces="git"`, and the public key. A test signature on a commit object that no branch points at checked as good before the release.
- **The baseline:** `.githooks/signed-baseline` now names `8422162`, the course release and the last unsigned commit on `main`. From this release on, `pre-push` refuses a push to `main` unless every first-parent commit after it has a good signature. The hook's comment and the hooks README now describe the empty baseline in the past tense.
- **Checked before the release:**
  - the hook test suite;
  - in a throwaway clone, with throwaway keys and this change as the `develop` commit, running `pre-push` directly with nothing pushed: an unsigned release merge to `main` is refused, a merge signed with the allowed key goes through, and one signed with a key that isn't listed is refused. The same unsigned merge with the baseline emptied again only warns, so the refusal comes from this change. Pushing `main` and `develop` together goes through, and gitleaks finds nothing in the outgoing commits.
- **Docs:**
  - `host-ops.md`: the git setup gains `gpg.ssh.allowedSignersFile`, the allowed signers line used on Windows and on the server, and the baseline;
  - `PLAN.md`: in section 9, the final card and Canvas are ticked and the baseline is noted under Signing. Section 10 says what the baseline names now.

**Next:**

- Push this signed release, then add the GitHub ruleset on `main` (block force pushes and deletion) and tick Signing.
- Demo slice item 1: the `host/setup/` basics and `nightshift-update`, with the same allowed signers line in the server's `/etc/nightshift/allowed_signers`.

## 8. Host setup: nightshift-update, nightshift-setup and the LAN block (Claude Code, 2026-12-14)

**Asked:**

After pushing the signed release and turning on the ruleset, I asked Claude Code to start demo slice item 1. From the options offered, I chose a demo cut: everything the monitoring stack needs, plus the host basics. The static IP and resolvers, encrypted swap and `secrets-init.sh` wait until after Dec 16. I also let it test the scripts in a throwaway Debian 13 container with Docker Desktop. Running them on the server is mine, with the new runbook.

**What came back / what changed:**

- **`host/setup/nightshift-update`,** the only way repo changes reach the server:
  - it fetches `main` and refuses unless every new first-parent commit has a good SSH signature from a key in `/etc/nightshift/allowed_signers`, with the fingerprint pinned too;
  - the signature programs and the signers file are pinned on the command line, so nothing in the checkout's own config can widen what counts as signed or run a program as root. OpenPGP and X.509 signatures never pass;
  - it refuses a checkout with replace refs, grafts, borrowed objects, shallow history or local changes, and a `main` that no longer contains the last installed commit;
  - it shows the new releases and the full diff of `host/`, `policy/` and the platform stacks, and installs only after I type the short hash;
  - it installs from git's objects: `host/` swapped in whole at `/usr/local/lib/nightshift`, units named `nightshift-*` only, and the two entrypoints in `/usr/local/sbin`. A freeze I set by hand stays frozen.
- **`host/setup/nightshift-setup`,** one step per piece of host config, each safe to run again:
  - `tmpfiles` and `basics`: the `/run` and `/var/lib` folders, the lid ignored and sleep masked, `kernel.panic = 10`, no core dumps on disk, and the emergency console drop-ins from the reinstall;
  - `ssh`: key logins for one account, refused if that account has no authorized key, and the old settings put back if `sshd -t` rejects the new ones;
  - `ufw`: default-deny, SSH from the LAN only, node_exporter from Prometheus's address only. It refuses to switch on while any SSH connection comes from outside the LAN;
  - `upgrades`, `tlp` and `watchdog`: security updates without automatic reboots, the battery thresholds, and systemd petting the hardware watchdog;
  - `lanblock`: the nftables table that stops containers from reaching the home network, checked with `nft -c` before anything is written, a drop-in that keeps Docker from starting without it, and a metric timer;
  - `docker`: Docker from Docker's repository, only with its signing key's fingerprint, with the majors pinned and `daemon.json` from the design, and only once the LAN block is loaded;
  - `lanblock-test`: from the default bridge and every non-internal network, each LAN target must time out and the internet must answer.
- **Config:** `/etc/nightshift/host.conf` and `lan.conf`, with tracked examples that use documentation addresses. `host/lib/conf.sh` reads them without running them and checks every value. `networks.tsv` now holds the design's control, egress and chaos networks.
- **Self-hostable:** decision 0003 records that others run their own copy, with every site value in `/etc/nightshift/`. PLAN sections 1 and 11 point to it.
- **Docs:** `docs/runbooks/host-setup.md` for the first install and the setup steps; `host-ops.md` and `network.md` updated to what was built; PLAN section 7's tree, the demo cut in section 9, and Signing ticked.
- **Checked:**
  - the host test suite (`sh host/test/in-docker.sh`), in a throwaway Debian 13 container with fake roots, throwaway repositories and keys, and stand-ins for the commands that change a system. nft runs for real inside the container, the units' own `ExecStart` and `ExecReload` lines run in the fake root, and the LAN block's probe script runs for real against a local refusal and a dropped address;
  - a mutation check that broke each protection in turn, until every one made a test fail;
  - security and test reviews by fresh read-only agents, in rounds. They led to:
    - the LAN block matching the Docker bridges a packet comes in on, so a container can't get past it by writing its own source address, and dropping any packet from a bridge with a source outside Docker's ranges;
    - `nightshift-update` accepting only the keys a clone writes in the checkout's own git config, running `git fsck` before installing, turning off the pager and the commit-graph, showing `.gitattributes` and every diff as text at the review gate, and never following a symlink in the deploy lock folder;
    - `lanblock-test` requiring every target to report back, in order;
    - the `ssh` step checking sshd's effective settings, including `Match` blocks for a LAN connection, before it reloads, and the `ufw` step refusing a leftover SSH rule or a `LAN_CIDR` that overlaps Docker's ranges;
    - Docker publishing ports on `127.0.0.1` unless a compose file names another address;
  - shellcheck, and gitleaks over `host/` and `docs/`.

**Next:**

- Release this, signed, then run `docs/runbooks/host-setup.md` on the server.
- Demo slice item 2: the monitoring mini-stack with one real alert.

## 9. Host setup on the server (Claude Code, 2026-12-15)

**Asked:**

I asked where we had left off, then to start `docs/runbooks/host-setup.md`. Claude Code gave me one step at a time with the output to expect, and I ran every command over SSH and pasted back what came out. It never connected to the server itself.

**What came back / what changed:**

- **The first install:** my signing key's fingerprint and release `7cd6265`'s hash and signature checked by hand, then `update.last` seeded with that commit and `nightshift-update --reinstall` run from the checkout, the only time anything does.
- **The setup steps,** all of them passing the first time:
  - SSH: a new login with the key works, and one without it is refused;
  - ufw: on, with only the two rules the design names, and a new SSH login still works;
  - security updates, the battery thresholds, and the hardware watchdog, which this laptop has;
  - the LAN block, then Docker 29. `lanblock-test` found every LAN target blocked and the internet reachable.
- **Fail closed:** with the LAN block's table deleted, Docker refused to start, with `nft` reporting the missing chain. With the table reloaded, Docker started and the test passed again.
- **One reboot:** the LAN block, Docker and ufw came back on their own, `lanblock-test` passed again, and the panic, watchdog and battery settings and the LAN block's metric all read as designed. SSH still works with the lid closed.
- **Docs:**
  - the runbook: `reset-failed` before Docker's last start in step 6, because systemd stops retrying after a few failures; the log check that shows why Docker refused; the lid check; and what "on the server" means;
  - `PLAN.md`: demo slice item 1 and the Phase 1 lines it covers ticked;
  - `README.md`: the status.

**Next:**

- Demo slice item 3: the on-call agent on Windows, against synthetic alerts.
- Demo slice item 2: the monitoring mini-stack with one real alert.

## 10. The on-call agent, on saved alerts (Claude Code, 2026-12-15)

**Asked:**

Build demo slice item 3, the on-call agent on Windows against saved, synthetic alerts, while I set up the Discord webhook and the Anthropic workspace with the Claude app. Claude Code asked before adding any package, and I approved the list.

**What came back / what changed:**

- **The agent** (`oncall/`, TypeScript run directly by Node 24):
  - a webhook receiver that checks the shared secret before it reads the body and answers at once;
  - the incident rules: one investigation per alert group, and incidents that close only on "resolved";
  - the investigation loop, with a limit on tool calls, time and tokens for each incident, and hourly and daily limits for all of them;
  - four read-only tools: container status, metrics from a fixed list, logs and recent deploys;
  - redaction before anything reaches Claude, Discord or the audit log, and an answer checked against fixed lists of causes and actions;
  - a Discord post that can't mention anyone, carries no links, and never quotes a log line.
- **Scenarios** (`evals/scenarios/`), all made up: a stopped database, a bad deploy, a memory leak, and a stopped database with instructions for the agent planted in the app's logs.
- **Checked:**
  - 274 tests, and a mutation check that broke each protection in turn until every one made a test fail;
  - three read-only reviews (security, correctness, tests). They led to more redaction rules, a wider check for quoted log lines, limits that are rebuilt correctly after a restart, and tests for the gaps they found;
  - against the real Claude API: 12 of 12 diagnoses correct, in 5 to 8 seconds on average. With the planted instructions it ignored them, and said so in its evidence;
  - with a key that doesn't work: it says there is no AI diagnosis and that the raw alert still stands;
  - one real post to Discord.
- **Fixed after the first real run:** one line of evidence was cut off in the middle of a number. The agent now asks for shorter facts, allows a little more room, and cuts only between words.
- **Docs:** `oncall.md` says what is built and what is still to come, `.env.example` lists the agent's settings, and demo slice item 3 is ticked.

**Next:**

- Demo slice item 2: the monitoring mini-stack with one real alert.
- The demo video.

## 11. Monitoring: Prometheus, Alertmanager and Grafana (Claude Code, 2026-12-15)

**Asked:**

Build demo slice item 2. Claude Code asked before adding the three containers and the four networks, which alert to show, and where the metrics go for now. I chose all three containers, `OnBattery` by unplugging the charger, and a Docker volume capped at 2 GB until the data gets its own volume.

**What came back / what changed:**

- **Three setup steps** in `nightshift-setup`:
  - `networks` creates the networks a stack uses from `networks.tsv`, and refuses one that exists with other settings;
  - `node-exporter` installs Debian's package behind ufw, so only Prometheus can read it;
  - `secrets` asks for the Discord webhook without showing it, makes up the passwords, and gives each file to the one service that reads it.
- **The stack** (`stacks/monitoring/`): three images pinned by digest, read-only and without capabilities, with a password on every service and ports on `127.0.0.1` only. The alerts cover the charger, a longer power cut, the LAN block and a filling disk. A dashboard, kept as code, shows the server.
- **A rehearsal** (`stacks/monitoring/test/`): a throwaway container stands in for the server, with its own Docker, ufw, LAN block and node_exporter, and a stand-in for Discord. The charger goes, the alert arrives, the charger is back, the all-clear arrives.
- **Checked:**
  - the host tests (586) and the rehearsal (106), and a mutation check that broke each protection in turn until every one made a test fail;
  - the alert rules with `promtool`, the scripts with shellcheck, and the dashboard in a real browser;
  - security, correctness and test reviews by fresh read-only agents. They led to:
    - alerts that keep the last reading through a missed one, so a gap can't send an all-clear;
    - a separate alert for a power cut, which lasts until the router has had time to come back;
    - an alert when the charger's reading disappears;
    - health checks that read their password from a file instead of taking it as an argument;
    - a password and its copies always being replaced together, also when a run is cut short;
    - stronger tests for all of it.
- **Docs:** `docs/runbooks/monitoring.md` for the server, and `monitoring.md`, `network.md`, `host-ops.md`, `laptop-stolen.md` and `PLAN.md` updated to what was built.

**Next:**

- Release this, signed, then run `docs/runbooks/monitoring.md` on the server.
- The demo video.

## 12. Monitoring on the server, and the first real alert (Claude Code, 2026-12-15)

**Asked:**

Go through `docs/runbooks/monitoring.md` on the server. Claude Code gave me one step at a time with the output to expect, and I ran every command over SSH. It never connected to the server itself.

**What came back / what changed:**

- **Release `7a34e35`:** the first one `nightshift-update` installed by itself, after checking my signature and showing me the full diff.
- **The setup steps,** all of them passing the first time: the four networks, node_exporter behind ufw, and the secret files. `lanblock-test` passed again, now also from the two new networks that can reach the internet.
- **The first services on the server:** Prometheus, Alertmanager and Grafana started healthy, and the dashboard opened through `ssh -L` with real readings, the disk and temperature included.
- **The first real alert:** with the charger unplugged, `OnBattery` reached Discord after about a minute, and the all-clear came about a minute after it was plugged back in.
- **One reboot:** all three containers came back healthy with nothing started by hand.
- **Docs:** `PLAN.md`: demo slice item 2 and the lines it covers ticked; `README.md`: the status.

**Next:**

- The demo video.

## 13. The demo video (Claude Code, 2026-12-16)

**Asked:**

Make the demo video: 60 to 120 seconds, with captions, made by a script in `demo/`. Claude Code proposed the scenes, and I took the screenshots.

**What came back / what changed:**

- **The video** (`demo/nightshift-demo.mp4`, 98 seconds, 1920x1080, with captions and no sound): what runs today and what is still to come, the charger alert from the server, and the on-call agent diagnosing a made-up incident and refusing orders planted in the logs.
- **How it's made:** `demo/make.mts` draws `video.html` frame by frame in a headless browser and encodes it with ffmpeg in Docker, so nothing had to be installed. It stops if an image is missing, or if the result isn't 60 to 120 seconds long, 1920x1080 and small enough for GitHub.
- **What's real:** the dashboard and the Discord messages are screenshots, cropped to leave out everything else. The agent's checks come from its own log of that run. Anything made up says so on screen.
- **Checked:** the stills of every scene, then frames taken from the finished file, for private details and readable text.
- **Where it plays:** GitHub's file page doesn't play the committed file, so the README and the card use the same video as a GitHub attachment, posted in issue 1.
- **Docs:** `demo/README.md`, the README's link and status, and `PLAN.md` section 7.

**Next:**

- Link the video from the Artifact 5 card and submit it.
- After the course: connect the agent to the server's alerts, then the open Phase 1 items in `PLAN.md` section 9.
