#!/bin/bash
# secrets-init.sh: makes the server's secret files (docs/design/host-ops.md,
# "Server-side state"). Run it with: sudo nightshift-setup secrets
#
# Files go to /etc/nightshift/secrets/<consumer>/<name>, mode 0400, owned by the
# user that service's container runs as, in folders only root can open. Values from
# elsewhere are asked for with read -rs, never taken as arguments, and checked.
# Passwords are made up here. Nothing secret is printed or passed as an argument.
#
# A file that exists is kept. To change one, delete it and run this again, then run
# the commands it prints. A password, its copies and its hash are one set: when any
# file of a set is missing, the whole set is made again. The old files go first, so a
# run that is cut short can't leave a set that looks whole but doesn't match.
#
# Every secret here needs a row in docs/runbooks/laptop-stolen.md.
set -euo pipefail
umask 077
export LC_ALL=C

die() {
  echo "secrets-init.sh: $*" >&2
  exit 1
}

[ "$(id -u)" = 0 ] || die "run it as root: sudo nightshift-setup secrets"
dir=${NS_ROOT-}/etc/nightshift/secrets
stack=/opt/nightshift/stacks/monitoring/compose.yml
# The users the images run as: nobody in Prometheus's and Alertmanager's, grafana in Grafana's.
NOBODY=65534:65534
GRAFANA=472:0
LOGIN=nightshift

made=no
grafana_made=no
install -d -m 0755 "${NS_ROOT-}/etc/nightshift"
install -d -m 0750 -o root -g root "$dir" "$dir/prometheus" "$dir/alertmanager" "$dir/grafana"

# put_secret <consumer/name> <uid:gid>: writes stdin there, whole or not at all.
put_secret() {
  local new="$dir/$1.new"
  rm -f "$new"
  cat >"$new"
  [ -s "$new" ] || die "nothing to write to $1."
  chown "$2" "$new"
  chmod 0400 "$new"
  mv -f "$new" "$dir/$1"
  echo "  made $1"
}

# have <consumer/name>...: true when every one exists and isn't empty.
have() {
  local f
  for f in "$@"; do [ -s "$dir/$f" ] || return 1; done
  echo "  kept $*"
}

# clear_set <consumer/name>...: removes the old files of a set about to be made again.
clear_set() {
  local f
  for f in "$@"; do rm -f -- "${dir:?}/${f:?}"; done
}

random() {
  local value
  value=$(head -c 24 /dev/urandom | od -An -v -tx1 | tr -d ' \n')
  [[ $value =~ ^[0-9a-f]{48}$ ]] || die "can't make a random password."
  printf '%s' "$value"
}

# web_yml <password>: the web config Prometheus and Alertmanager read for basic auth.
web_yml() {
  local hash
  hash=$(printf '%s' "$1" | mkpasswd --method=bcrypt --rounds=10 --stdin) || die "mkpasswd failed."
  # shellcheck disable=SC2016
  [[ $hash =~ ^\$2[aby]\$10\$[./A-Za-z0-9]{53}$ ]] || die "mkpasswd didn't give a bcrypt hash."
  printf 'basic_auth_users:\n  %s: "%s"\n' "$LOGIN" "$hash"
}

# The Discord webhook for raw alerts.
if ! have alertmanager/discord_webhook; then
  printf 'Discord webhook for #alerts (nothing shows as you paste): ' >&2
  IFS= read -rs hook || true
  echo >&2
  [[ $hook =~ ^https://(canary\.|ptb\.)?discord(app)?\.com/api/webhooks/[0-9]{15,25}/[A-Za-z0-9_-]{40,120}$ ]] ||
    die "that isn't a Discord webhook address. Nothing was saved; run this again."
  printf '%s' "$hook" | put_secret alertmanager/discord_webhook "$NOBODY"
  unset hook
  made=yes
fi

# Prometheus's password: its own, for its self-scrape and health check, and Grafana's copy.
set_files=(prometheus/password prometheus/web.yml grafana/prometheus_password)
if ! have "${set_files[@]}"; then
  password=$(random)
  web=$(web_yml "$password")
  clear_set "${set_files[@]}"
  printf '%s' "$password" | put_secret prometheus/password "$NOBODY"
  printf '%s\n' "$web" | put_secret prometheus/web.yml "$NOBODY"
  printf '%s' "$password" | put_secret grafana/prometheus_password "$GRAFANA"
  made=yes
fi

# Alertmanager's password: its own, for its health check, and Prometheus's copy.
set_files=(alertmanager/password alertmanager/web.yml prometheus/alertmanager_password)
if ! have "${set_files[@]}"; then
  password=$(random)
  web=$(web_yml "$password")
  clear_set "${set_files[@]}"
  printf '%s' "$password" | put_secret alertmanager/password "$NOBODY"
  printf '%s\n' "$web" | put_secret alertmanager/web.yml "$NOBODY"
  printf '%s' "$password" | put_secret prometheus/alertmanager_password "$NOBODY"
  made=yes
fi

# Grafana's admin password. Grafana reads it only on its first start.
if ! have grafana/admin_password; then
  random | put_secret grafana/admin_password "$GRAFANA"
  grafana_made=yes
fi

if [ "$made" = yes ]; then
  echo "If the monitoring stack is already running, recreate it so it reads the new files:"
  echo "  sudo docker compose -f $stack up -d --wait --force-recreate"
fi
if [ "$grafana_made" = yes ]; then
  echo "If Grafana has run before, it keeps its old admin password until you give it the new one:"
  echo "  sudo cat /etc/nightshift/secrets/grafana/admin_password | sudo docker compose -f $stack exec -T grafana grafana cli admin reset-admin-password --password-from-stdin"
fi
