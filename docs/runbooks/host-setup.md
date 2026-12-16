# Host setup: the first install and the setup steps

Run this once after `reinstall-server.md`, from Windows and over SSH to the server. It installs `nightshift-update` from a signed release, then runs `nightshift-setup`'s steps: the host basics, ufw, the LAN block and Docker. It takes about 45 minutes.

- **Before you start:** the release you're installing is signed and pushed to `main`. On Windows, note its full hash: `git rev-parse origin/main`.
- **Keep a second SSH window open** for the `ssh` and `ufw` steps, and check that you can still log in before closing the first one.
- **"On the server" means in the SSH window,** not at the laptop's own keyboard. The prompt shows which machine a window is on.
- What each step does is in `host/setup/nightshift-setup`'s header and `docs/design/host-ops.md`.

---

## 1. Trust your signing key on the server

On **Windows**, copy the allowed signers file across (it holds only your public key):

```powershell
scp "$HOME\.ssh\nightshift_allowed_signers" nightshift:/tmp/allowed_signers
```

On the **server**:

```bash
sudo install -d -m 0755 /etc/nightshift
sudo install -m 0644 -o root -g root /tmp/allowed_signers /etc/nightshift/allowed_signers && rm /tmp/allowed_signers
awk '{ print $3, $4 }' /etc/nightshift/allowed_signers | ssh-keygen -lf -
```

The last line prints `SHA256:…`. It must match your signing key's fingerprint on Windows (`ssh-keygen -lf "$HOME\.ssh\nightshift_signing.pub"`).

## 2. Clone the repo and check the release by hand

```bash
sudo apt install -y git
sudo git clone https://github.com/<your-github-user>/nightshift.git /opt/nightshift
sudo git -C /opt/nightshift -c gpg.ssh.allowedSignersFile=/etc/nightshift/allowed_signers \
  log -1 --format='%H %G? %GF %s'
```

Check all three before going on:
- the hash is the one you noted on Windows;
- the second field is `G`;
- the fingerprint is your signing key's.

## 3. Seed update.last and install

`nightshift-update` checks every release after the commit in `update.last`, so this first one is the commit you just checked by hand:

```bash
sudo install -d -m 0755 /var/lib/nightshift
sudo git -C /opt/nightshift rev-parse HEAD | sudo tee /var/lib/nightshift/update.last
sudo bash /opt/nightshift/host/setup/nightshift-update --reinstall
```

This is the only time anything runs from the checkout. From now on, `nightshift-update` and `nightshift-setup` are in `/usr/local/sbin`, and the host scripts in `/usr/local/lib/nightshift`.

## 4. This server's settings

```bash
sudo install -m 0644 /usr/local/lib/nightshift/setup/host.conf.example /etc/nightshift/host.conf
sudo install -m 0644 /usr/local/lib/nightshift/setup/lan.conf.example /etc/nightshift/lan.conf
sudoedit /etc/nightshift/host.conf    # ADMIN_USER: the account you SSH in with
sudoedit /etc/nightshift/lan.conf     # LAN_CIDR: your home network's range
ip -4 -br addr                        # helps with LAN_CIDR: an address/24 here means <network>.0/24
```

The values never go in the repo.

## 5. Run the setup steps

Run them in this order. Each one prints what it did, and each can run again safely.

```bash
sudo nightshift-setup tmpfiles basics
sudo nightshift-setup ssh
```

In your **second window**: `ssh nightshift` must still log you in, and `ssh -o PubkeyAuthentication=no nightshift` must be refused.

```bash
sudo nightshift-setup ufw
```

`ssh` also checks what sshd will really use (`sshd -T`, in general and for your account connecting from the LAN), so another file or a `Match` block that turns password logins back on, or lets a second account in, stops it before the reload. `ufw` refuses to switch on while any SSH connection comes from outside `LAN_CIDR`. In your second window, `ssh nightshift` must still work.

```bash
sudo nightshift-setup upgrades tlp watchdog
sudo nightshift-setup lanblock
sudo nightshift-setup docker
sudo nightshift-setup lanblock-test
```

`lanblock-test` must end with `LAN block test passed`. Every LAN target is reported as `blocked`, and the internet still answers.

## 6. Check that Docker fails closed

Docker must refuse to start without the LAN block:

```bash
sudo systemctl stop docker.service docker.socket
sudo nft delete table inet nightshift
sudo systemctl start docker.service       # must FAIL
sudo journalctl -u docker.service -n 12 --no-pager   # nft: No such file or directory, lan_block
sudo systemctl reload nightshift-lanblock.service
sudo systemctl reset-failed docker.service
sudo systemctl start docker.service       # now works
sudo nightshift-setup lanblock-test       # passes again
```

Docker retries a failed start a few times on its own, until systemd refuses more ("Start request repeated too quickly"). `reset-failed` clears that count, so the last start isn't refused for it.

## 7. Reboot once (your call)

```bash
sudo systemctl reboot
```

After it comes back:
- `systemctl is-active nightshift-lanblock docker` shows `active` twice;
- `sudo nightshift-setup lanblock-test` passes;
- `cat /var/lib/nightshift/metrics/lanblock.prom` shows `nightshift_lanblock_loaded 1` within 5 minutes;
- with the lid closed for a minute, `ssh nightshift` still logs you in.

---

## Later releases

```bash
sudo nightshift-update
```

It fetches `main`, refuses anything without a good signature from your key, shows the new releases and the full diff of `host/`, `policy/` and the platform stacks, and installs only after you type the short hash it asks for. If a step's files changed, run that step again.

## If something goes wrong

| Problem | Fix |
|---|---|
| Locked out after `ssh` or `ufw` | Log in at the laptop's console. Then either `sudo ufw disable`, or `sudo rm /etc/ssh/sshd_config.d/10-nightshift.conf && sudo systemctl reload ssh`. Fix `host.conf` or `lan.conf` and run the step again. |
| `nightshift-update` refuses the checkout (not at update.last, local changes, its own git config, replace refs and so on) | Something changed `/opt/nightshift` by hand. Don't run git as root inside it: its config could run a program. Move it aside with `sudo mv /opt/nightshift /root/nightshift.suspect`, then redo steps 2 and 3, checking the release by hand and seeding `update.last` with it. Look at the old copy later, as a normal user, from a copy. |
| `nightshift-update` refuses a signature | Check the release on Windows with `git verify-commit` and the fingerprint. Never edit `allowed_signers` to make it pass. |
