# Workstation compromised: cut it off and move to new keys

Use this when the Windows laptop may be running code you don't trust: malware, a package or tool that behaved badly, or a laptop that was lost or out of your hands. That laptop holds the private halves of the signing key and the SSH login key, the tunnel's `cert.pem`, and your signed-in sessions.

This runbook stops the workstation from changing the server, checks what reached the server, and moves you to new keys made on a clean machine. It takes one to two hours.

**Don't use the workstation for any step.** Use the server's own keyboard and screen, and a clean device (your phone or another trusted computer) for the web accounts.

`nightshift-deploy` and `nightshift-update` are built in Phase 1 (`docs/design/deploy.md`, `docs/design/host-ops.md`). If their commands change, update this runbook in the same commit.

---

## 1. At the server console, cut off the workstation

1. Log in at the console as your user.
2. Freeze deploys, so nothing new deploys while you check:
   ```bash
   sudo nightshift-deploy freeze
   ```
3. Remove the workstation's keys. Delete the lines for the login key and the signing key:
   ```bash
   nano ~/.ssh/authorized_keys
   sudoedit /etc/nightshift/allowed_signers
   ```
   With no signer left in `allowed_signers`, `nightshift-update` refuses every new commit.
4. End any open SSH sessions:
   ```bash
   loginctl list-sessions
   sudo loginctl terminate-session <id>   # for each session that isn't the console
   ```

**Check:** `ssh nightshift` from the workstation is refused, and `test -e /run/nightshift/deploy/deploy.frozen && echo frozen` prints `frozen`. The freeze is a file under `/run`, so a reboot clears it. If the server restarts before step 4, freeze again.

## 2. Audit `main` since the last known-good update

1. Check that `update.last` holds a full commit hash, and compare it with your own record of the last update (the short SHA you typed at the review gate):
   ```bash
   last=$(cat /var/lib/nightshift/update.last)
   [[ $last =~ ^[0-9a-f]{40}$ ]] && echo "$last" || echo "update.last is not a full commit hash: stop and investigate"
   ```
2. List what's on `main` since then. `/opt/nightshift` is root-owned, so every git command on it runs with `sudo`:
   ```bash
   sudo git -C /opt/nightshift fetch -q origin main
   sudo git -C /opt/nightshift log --first-parent --format='%h %ad %an %s' --date=short "$last..origin/main"
   ```
   The old signing key may have been copied, so a good signature proves nothing now. Compare each commit with the releases you remember making. If you don't recognise one, repair `main` from a clean machine before the next update.
3. Check the installed copy hasn't moved past `update.last`: `sudo git -C /opt/nightshift rev-parse HEAD` must print the same hash.
4. Check the running apps: `sudo nightshift-deploy status` lists each app's digest. For any digest you didn't release, run `sudo nightshift-deploy rollback <app>`, which also holds that revision. Then run `status` again to confirm the app is on a digest you know.
5. From the clean device, look at GitHub:
   - recent commits and branches on `nightshift` and on every hosted app's repo;
   - new GHCR package versions;
   - repository settings: deploy keys, webhooks, Actions secrets, collaborators and rulesets;
   - your account's security log.

## 3. Rotate your sessions, from the clean device

For GitHub, Cloudflare, Discord and Anthropic, and for Healthchecks, Tailscale and Backblaze once you have them:
1. Change the password.
2. Sign out every other session.
3. Check that no second factor or passkey was added or changed.
4. Revoke any token, OAuth app or API key you don't recognise.

Then, for each account:
- **GitHub:** remove the workstation's SSH and signing keys from your account, and revoke every personal access token made on it.
- **Cloudflare:** treat `cert.pem` as copied. Delete the tunnel and create a new one from the clean machine (step 1 of `laptop-stolen.md`), and review the account's API tokens.
- **Anthropic:** revoke any key that was ever on the workstation, for example one used for local evals.
- **Discord:** delete and re-create any webhook whose URL was ever on the workstation.

## 4. Make new keys on a clean machine

A clean machine is a freshly reinstalled Windows or another trusted computer. Don't use the old workstation until it's wiped.

1. Create a new signing key and a new login key, as in `docs/design/host-ops.md`, with new passphrases. Never `ssh-add` either one.
2. At the server console, add the new public keys to `~/.ssh/authorized_keys` and `/etc/nightshift/allowed_signers`. The principal must match your commit email.
3. Add the new keys to GitHub, one for authentication and one for signing.
4. Set `update.last` only once the audit is clean, to a commit hash you checked by hand.
5. Unfreeze deploys: `sudo nightshift-deploy unfreeze`.

**Check:**
- `ssh nightshift` works from the clean machine with the new key, and the host-key fingerprint matches the one shown at the console.
- A signed test release passes `nightshift-update`'s signature check.

---

## Afterwards

- Wipe and reinstall the old workstation before using it again.
- Write the `LOG.md` entry: what happened, what was rotated and when, with no IDs, URLs or tokens.
