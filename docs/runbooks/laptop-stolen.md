# Laptop stolen: revoke every secret on the server

Use this when the server (the T480s) is stolen or lost, or was out of your hands long enough for its disk to be copied. The disk isn't encrypted (`docs/decisions/0002-disk-encryption.md`), so **treat every secret on it as copied**. This runbook makes each one useless, in a fixed order: first the credentials that serve traffic, spend money or post messages, then the rest.

It takes about an hour. Work from the Windows laptop, with your password manager and second factors at hand. If the Windows laptop may be compromised too, follow `workstation-compromised.md` first, from a clean device.

---

## Before you start

- **If the laptop comes back, don't boot it on your network.** Reinstall it with `reinstall-server.md` and new secrets.
- **Keep a record as you go:** tick each step and note the time. It becomes a `LOG.md` entry, with no IDs, URLs or tokens in it.
- **Your own keys stay valid.** The server only ever held the public halves of your SSH login key and signing key (`~/.ssh/authorized_keys` and `/etc/nightshift/allowed_signers`). The private halves are on Windows.

## Secret inventory

Every secret the server holds has a row here. This table is kept by hand, together with `host/setup/secrets-init.sh`. Later it's generated from the script's inventory, and CI checks that every secret has a row (PLAN section 10).

| Secret | On the server | Revoke in | Step |
|---|---|---|---|
| Tunnel credentials (`<UUID>.json`) | `/etc/nightshift/secrets/cloudflared/` | Cloudflare | 1 |
| Anthropic API key | the on-call agent's secrets folder | Anthropic Console | 2 |
| Discord webhooks (alerts, incidents, handoff) | Alertmanager's and the agent's secrets folders | Discord channel settings | 3 |
| Discord bot token (executor, Moonshot) | the executor's secrets folder | Discord Developer Portal | 3 |
| GitHub tokens (fine-grained, read-only, with an expiry) | the folder of the tool that uses them | GitHub settings | 4 |
| Healthchecks ping URLs | the pinging units' secrets folders | Healthchecks.io | 5 |
| B2 application key (off-site backups) | the restic secrets folder | Backblaze | 6 |
| Tailscale node key (optional, D-4) | Tailscale's state directory | Tailscale admin console | 7 |
| SSH host keys | `/etc/ssh/` | your `known_hosts` | 8 |
| Database passwords | `/etc/nightshift/secrets/<app>/`, `<app>-migrate/`, `nightshift-db` roles | the new install | 9 |
| Prometheus, Alertmanager, Grafana, amtool, on-call webhook and chaos credentials | their secrets folders | the new install | 9 |
| Home Wi-Fi password, if it was ever entered | its network config | the router | 10 |
| Restic password | `/etc/nightshift/secrets/restic/` | a new repo | 11 |

---

## 1. Delete the Cloudflare tunnel

The credentials file is enough to run the tunnel, so this comes first. `cert.pem` stays on Windows (`docs/design/network.md`), so run these there:

```powershell
cloudflared tunnel list
cloudflared tunnel cleanup nightshift
cloudflared tunnel delete nightshift
```

If `delete` refuses because a connector is still connected, delete the tunnel in the Cloudflare Zero Trust dashboard, under the tunnels list.

**Check:** `cloudflared tunnel list` no longer shows `nightshift`, and each public hostname returns a Cloudflare error page instead of the app. The DNS records still point at the old tunnel ID. Update them when you create the new tunnel during the reinstall.

## 2. Revoke the Anthropic key

In the Anthropic Console, open the Nightshift workspace's API keys and disable or delete the server's key. The workspace's spend limit caps the cost until you do.

**Check:** the key shows as disabled or is gone. Look at the workspace's usage for anything after the time of the theft.

## 3. Delete the Discord webhooks (and later the bot token)

In the private Discord server, open each Nightshift channel's settings, go to its webhooks under Integrations, and delete every webhook the server used.

Once the executor exists (Moonshot), also reset its bot token in the Discord Developer Portal.

**Check:** no Nightshift webhook is left in any channel's list.

## 4. Revoke the GitHub tokens

In GitHub's developer settings, revoke every fine-grained token made for the server. Then check that the server never held anything else:
- your account's SSH keys;
- each repository's deploy keys.

**Check:** no token for the server is left in the list. The account's security log shows nothing you don't recognise since the theft.

## 5. Replace the Healthchecks ping URLs

A ping URL can't be changed. For each Nightshift check, create a new check with the same schedule and grace time, and delete the old one. Revoke any Healthchecks API key the server held.

**Check:** only the new checks are left. The new ping URLs go on the new install only, through `secrets-init.sh`.

## 6. Revoke the B2 key

Once the off-site repo exists: in Backblaze, delete the application key the server used. Step 11 deals with the repo itself.

**Check:** the key is gone from the application keys list.

## 7. Delete the Tailscale node

If Tailscale is set up (D-4): in the admin console, remove the server's machine. Tagged nodes don't expire, so it stays trusted until you remove it.

**Check:** the machine is gone from the list.

## 8. Forget the server's SSH host keys

On Windows:

```powershell
ssh-keygen -R nightshift
ssh-keygen -R <server IP>
```

**Never accept the old fingerprint again.** After the reinstall, check the new one at the console (`reinstall-server.md`).

## 9. Rotate the database passwords and other server-only credentials

These are only valid on the server itself, but they were copied. The reinstall gives every one of them a new value through `secrets-init.sh`:
- the app and `<app>_migrate` roles in `app-postgres`;
- the `nightshift-db` roles;
- Prometheus and Alertmanager basic auth, Grafana's admin password, the amtool credentials, the on-call webhook secret, and `CHAOS_TOKEN`.

**Never reuse an old value**, even one from your password manager.

## 10. Change the home Wi-Fi password, if it was ever on the server

The server runs on wired Ethernet. If a Wi-Fi password was ever entered on it, change it on the router and reconnect your devices.

## 11. Treat the restic password as burned

Changing a restic password doesn't change the repo's master key, so the copied password still opens the data. Instead:
1. After the reinstall, create a **new** off-site repo with a new password and a new B2 key.
2. Run a backup and a restore test into it (`docs/design/backups.md`).
3. Only then delete the old repo. Object lock may delay deleting it.

## 12. Assume the backup drive is gone and readable

If the backup drive was taken with the laptop, treat everything on it as read. Order a new drive and start a new local repo on it.

---

## Afterwards

- **Your user password** on the server was unique, but its hash was on the disk. If you ever used it anywhere else, change it there.
- **Reinstall** on replacement hardware with `reinstall-server.md`, then `host/setup/` with new secrets.
- **Write the `LOG.md` entry:** what was revoked and when, with no IDs, URLs or tokens.

## Practice run

The plan asks for one revocation to be practised before the first token goes on the server. The cheapest is step 3:
1. Create a throwaway webhook in the private Discord server.
2. Delete it, following step 3.
3. Confirm it's gone from the channel's webhook list.
4. Note anything in this runbook that didn't match the site, and fix it.
