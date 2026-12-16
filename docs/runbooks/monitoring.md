# Monitoring: the first start, and one real alert

Run this after `host-setup.md`, from Windows and over SSH to the server. It puts Prometheus, Alertmanager and Grafana on the server, then sends one real alert to Discord by unplugging the charger. It takes about 30 minutes.

- **Before you start:** the release that holds `stacks/monitoring/` is signed and pushed to `main`, and the private Discord server has an `#alerts` channel with its own webhook. Keep the webhook's address in Discord until step 2 asks for it.
- **"On the server" means in the SSH window.** The laptop stays on its charger until step 5.
- What each part does is in `docs/design/monitoring.md`.

---

## 1. Install the release

```bash
sudo nightshift-update
```

It shows the new commits and the full diff, and goes on only after you type the short hash it asks for.

## 2. The networks, the server's metrics and the secrets

```bash
sudo nightshift-setup networks node-exporter
```

`networks` lists four networks as created. `node-exporter` ends with `only Prometheus can reach it`. If it says it has no reading for the charger, stop here: the alert in step 5 couldn't fire.

```bash
sudo nightshift-setup secrets
```

It asks for the `#alerts` webhook. In Discord, open the channel's settings, then Integrations, then Webhooks, and copy the webhook's URL. Paste it into the SSH window with a right-click. Nothing shows as you paste. It then lists the files it made, never what is in them.

```bash
sudo nightshift-setup lanblock-test
```

It now also checks the two new networks that can reach the internet, `admin` and `egress_alertmanager`, and must end with `LAN block test passed`.

## 3. Start the stack

```bash
sudo docker compose -f /opt/nightshift/stacks/monitoring/compose.yml up -d --wait
```

The first start downloads the three images. It's done when all three containers are `Healthy`.

## 4. Open the dashboard

On **Windows**, in a new window that stays open:

```powershell
ssh -L 3000:127.0.0.1:3000 nightshift
```

In that SSH window, show Grafana's password, then open `http://localhost:3000` on Windows and log in as `admin`:

```bash
sudo cat /etc/nightshift/secrets/grafana/admin_password && echo
```

The home page is the **Nightshift server** dashboard: Power says `On mains`, LAN block says `On`, and no alert is firing.

## 5. One real alert

1. Unplug the laptop's charger. Within 15 seconds or so, Power says `On battery`.
2. Within about two minutes, `#alerts` gets **Alert: OnBattery**.
3. Plug it back in within five minutes or so (a longer outage also sends **PowerCut** a little later). Within about two minutes, `#alerts` gets **Resolved: OnBattery**.

## 6. Check that it comes back (your call)

```bash
sudo systemctl reboot
```

After it comes back, with nothing started by hand, this shows three containers as `healthy`, and the dashboard still has the data from before:

```bash
sudo docker compose -f /opt/nightshift/stacks/monitoring/compose.yml ps
```

---

## Later

- **After an update that changes `stacks/monitoring/`,** recreate the containers, because they read their config only when they start:

  ```bash
  sudo docker compose -f /opt/nightshift/stacks/monitoring/compose.yml up -d --wait --force-recreate
  ```

- **To change a secret,** delete its file in `/etc/nightshift/secrets/`, run `sudo nightshift-setup secrets`, then recreate the containers as above. Grafana reads its admin password only on its first start, so for that one, run the extra command the step prints.

## If something goes wrong

| Problem | Fix |
|---|---|
| A container isn't healthy | `sudo docker compose -f /opt/nightshift/stacks/monitoring/compose.yml logs --tail 30` says why. A missing file under `/etc/nightshift/secrets/` means `secrets` didn't finish: run it again. |
| `networks` says a network exists with other settings | Something else made it. Check what uses it (`sudo docker network inspect <name>`), remove it, and run the step again. |
| The dashboard shows `No data` for Power | `sudo journalctl -u prometheus-node-exporter -n 20`, then `sudo ufw status` (the node_exporter rule must be there). |
| The alert fires on the dashboard but not in Discord | `sudo docker compose -f /opt/nightshift/stacks/monitoring/compose.yml logs --tail 30 alertmanager`. A 401 or 404 from Discord means the webhook was deleted or pasted wrong: see "To change a secret". |
