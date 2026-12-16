#!/bin/bash
# Tests for the monitoring stack. Run it with in-docker.sh, never on the server.
#
#   static   the rules, their tests, the configs, and what compose.yml allows
#   live     the real setup steps, the real stack, and a stand-in for Discord: the
#            charger goes, the alert arrives, the charger is back, the all-clear arrives
set -u
if [ ! -f /.dockerenv ] || [ "${NS_STACK_TEST-}" != container ]; then
  echo "run.sh: this runs only inside a throwaway container: sh stacks/monitoring/test/in-docker.sh" >&2
  exit 1
fi
repo=/opt/nightshift
stack=$repo/stacks/monitoring
setup_files=$repo/host/setup/files
tsv=$repo/host/setup/networks.tsv
W=$(mktemp -d)
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
sections=${*:-static live}

passed=0 failed=0
ok() { passed=$((passed + 1)); echo "ok   - $1"; }
not_ok() { failed=$((failed + 1)); echo "FAIL - $1"; [ -z "${2-}" ] || printf '%s\n' "$2" | head -20 | sed 's/^/       | /'; }
yes_if() { local label=$1 out; shift; if out=$("$@" 2>&1); then ok "$label"; else not_ok "$label" "$out"; fi; }
no_if() { local label=$1 out; shift; if out=$("$@" 2>&1); then not_ok "$label" "$out"; else ok "$label"; fi; }
same() { if [ "$2" = "$3" ]; then ok "$1"; else not_ok "$1" "want: $2"$'\n'"got:  $3"; fi; }
must() { "$@" >"$W/must" 2>&1 || { echo "setup failed: $*" >&2; tail -20 "$W/must" >&2; exit 1; }; }

# ------------------------------------------------- the stand-in server's own setup
prepare() {
  [ -f /run/prepared ] && return
  must apt-get update -qq
  must apt-get install -y -qq --no-install-recommends ca-certificates curl gnupg jq nftables iproute2 ufw \
    python3-minimal procps util-linux
  must install -D -m 0644 "$setup_files/docker.sources" /etc/apt/sources.list.d/docker.sources
  must install -D -m 0644 "$setup_files/docker-apt-preferences" /etc/apt/preferences.d/docker
  must install -D -m 0644 "$setup_files/docker-daemon.json" /etc/docker/daemon.json
  mkdir -p /etc/apt/keyrings
  must curl -fsSL --proto '=https' https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  must apt-get update -qq
  must apt-get install -y -qq --no-install-recommends docker-ce docker-ce-cli containerd.io docker-compose-plugin
  # The host scripts where nightshift-update would put them.
  mkdir -p /usr/local/lib /etc/nightshift /var/lib/nightshift/metrics
  cp -R "$repo/host" /usr/local/lib/nightshift
  must nft -f "$setup_files/lanblock.nft"
  # Docker in a container: with cgroup v2, let it make groups with limits.
  if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
    mkdir -p /sys/fs/cgroup/init
    xargs -rn1 </sys/fs/cgroup/cgroup.procs >/sys/fs/cgroup/init/cgroup.procs 2>/dev/null || true
    sed -e 's/ / +/g' -e 's/^/+/' </sys/fs/cgroup/cgroup.controllers >/sys/fs/cgroup/cgroup.subtree_control || true
  fi
  dockerd >/var/log/dockerd.log 2>&1 &
  local n
  for n in $(seq 60); do docker info >/dev/null 2>&1 && break; sleep 1; done
  docker info >/dev/null 2>&1 || { tail -30 /var/log/dockerd.log >&2; echo "setup failed: dockerd" >&2; exit 1; }
  touch /run/prepared
}
compose() { docker compose -f "$stack/compose.yml" "$@"; }
tool() { local entry=$1 image=$2; shift 2; docker run --rm --network none -v "$stack:/m:ro" --entrypoint "$entry" "$image" "$@"; }

# ------------------------------------------------------------------------- static
static() {
  echo "== static"
  local prom am service name net
  compose config --format json >"$W/c.json" || { not_ok "compose.yml is valid"; return; }
  ok "compose.yml is valid"
  jqt() { local label=$1; shift; yes_if "$label" jq -e "$@" "$W/c.json"; }
  prom=$(jq -r .services.prometheus.image "$W/c.json")
  am=$(jq -r .services.alertmanager.image "$W/c.json")

  yes_if "the alert rules pass promtool's checks" tool promtool "$prom" check rules --lint=all --lint-fatal /m/prometheus/rules/host.yml
  yes_if "... and their tests" tool promtool "$prom" test rules /m/test/host_test.yml
  yes_if "prometheus.yml is valid" tool promtool "$prom" check config --syntax-only /m/prometheus/prometheus.yml
  yes_if "alertmanager.yml and its template are valid" docker run --rm --network none -v "$stack/alertmanager:/etc/alertmanager:ro" \
    --entrypoint amtool "$am" check-config /etc/alertmanager/alertmanager.yml

  jqt "the services are the three agreed" '(.services | keys) == ["alertmanager","grafana","prometheus"]'
  jqt "every image has an exact tag and a digest" 'all(.services[].image; test("^[a-z]+/[a-z]+:v?[0-9]+[.][0-9]+[.][0-9]+@sha256:[0-9a-f]{64}$"))'
  jqt "every container is read-only, without capabilities or new privileges" \
    'all(.services[]; .read_only and .cap_drop == ["ALL"] and .security_opt == ["no-new-privileges:true"])'
  jqt "... and sets nothing that isn't on this list" '[.services[] | keys[]] - ["cap_drop","command","cpus","entrypoint","environment","healthcheck","image",
    "mem_limit","networks","pids_limit","ports","read_only","restart","secrets","security_opt","tmpfs","volumes"] == []'
  jqt "... nor gives a volume options of its own" 'all(.volumes[]; has("driver_opts") or has("external") | not)'
  jqt "the health checks ask each service itself, with no password in their arguments" '(.services | map_values(.healthcheck.test)) == {
    "prometheus": ["CMD","promtool","check","ready","--http.config.file=/etc/prometheus/healthcheck.yml","--url=http://10.200.2.10:9090"],
    "alertmanager": ["CMD","amtool","alert","query","--http.config.file=/etc/alertmanager/healthcheck.yml","--alertmanager.url=http://127.0.0.1:9093"],
    "grafana": ["CMD","wget","-q","-O","/dev/null","http://127.0.0.1:3000/api/health"]}'
  jqt "... with memory, CPU and process limits, a health check and a restart policy" \
    'all(.services[]; .mem_limit and .cpus and .pids_limit and .healthcheck.test and .restart == "unless-stopped")'
  jqt "ports: Grafana's and Alertmanager's, on 127.0.0.1 only" \
    '[.services[] | .ports // [] | .[] | "\(.host_ip):\(.published)"] | sort == ["127.0.0.1:3000","127.0.0.1:9093"]'
  jqt "folders are mounted read-only, from this stack, and never made up" \
    --arg s "$stack/" 'all(.services[].volumes[] | select(.type == "bind"); .read_only and (.source | startswith($s)) and .bind.create_host_path == false)'
  jqt "no secret is an environment value" \
    '[.services[] | .environment // {} | to_entries[] | select(.key | test("PASS|SECRET|TOKEN|KEY|WEBHOOK|AUTH_B"; "i")) | select(.key | test("(__FILE|GRAVATAR)$") | not)] == []'
  jqt "Grafana: no sign-up, no anonymous access, no public dashboards or snapshots" \
    '.services.grafana.environment | .GF_USERS_ALLOW_SIGN_UP == "false" and .GF_AUTH_ANONYMOUS_ENABLED == "false" and .GF_PUBLIC_DASHBOARDS_ENABLED == "false" and .GF_SNAPSHOTS_ENABLED == "false"'

  # Networks: the design's members, external, with networks.tsv's fixed addresses.
  jqt "each service is on the design's networks" '(.services | map_values(.networks | keys)) ==
    {"alertmanager":["egress_alertmanager","obs"],"grafana":["admin","obs"],"prometheus":["obs","probe"]}'
  jqt "every network is external, under its own name" 'all(.networks | to_entries[]; .value.external and .value.name == .key)'
  same "nightshift-setup makes exactly those networks" "$(jq -r '.networks | keys | join(" ")' "$W/c.json")" \
    "$(sed -n 's/^NETWORKS=(\(.*\))$/\1/p' "$repo/host/setup/nightshift-setup" | tr ' ' '\n' | sort | xargs)"
  for net in obs probe; do
    same "Prometheus's address on $net is networks.tsv's" "prometheus=$(jq -r ".services.prometheus.networks.$net.ipv4_address" "$W/c.json")" \
      "$(awk -F'\t' -v n="$net" '$1 == n { print $7 }' "$tsv")"
  done
  jqt "... and no other service has a fixed one" '[.services | to_entries[] | select(.key != "prometheus") | .value.networks[] | select(. != null) | .ipv4_address // empty] == []'
  yes_if "Prometheus reads node_exporter at the probe gateway" grep -qF "\"$(awk -F'\t' '$1 == "probe" { print $5 }' "$tsv"):9100\"" "$stack/prometheus/prometheus.yml"
  jqt "Prometheus listens on its obs address only" '[.services.prometheus.command[] | select(startswith("--web.listen-address"))] == ["--web.listen-address=10.200.2.10:9090"]'

  # Secrets: each from its own service's folder, and the same files secrets-init.sh makes.
  jqt "each secret comes from its own service's folder" '. as $c | all(.services | to_entries[]; .key as $s | all(.value.secrets[].source; $c.secrets[.].file | startswith("/etc/nightshift/secrets/\($s)/")))'
  jq -r '.secrets[].file | ltrimstr("/etc/nightshift/secrets/")' "$W/c.json" | sort >"$W/used"
  grep -oE 'put_secret [a-z]+/[a-z_.]+' "$repo/host/setup/secrets-init.sh" | cut -d' ' -f2 | sort >"$W/made"
  yes_if "... and they are exactly the files secrets-init.sh makes" diff "$W/used" "$W/made"
  yes_if "Discord's webhook is read from its file" grep -qxF '      - webhook_url_file: /run/secrets/discord_webhook' "$stack/alertmanager/alertmanager.yml"
  no_if "... and no config holds a webhook address" grep -rIlE --exclude-dir=test 'discord(app)?\.com/api/webhooks' "$stack"
}

# --------------------------------------------------------------------------- live
cleanup() {
  compose down -v >/dev/null 2>&1
  [ -z "${hook_pid-}" ] || kill "$hook_pid" 2>/dev/null
}
in_c() { local s=$1; shift; compose exec -T "$s" "$@"; }
# prom <path> [curl option...]: asks Prometheus, through Grafana's container, with the password.
prom() { in_c grafana sh -c 'printf "user = \"nightshift:%s\"\n" "$(cat /run/secrets/grafana_prometheus_password)" | curl -fsS --max-time 10 -K - "$@"' _ "http://10.200.2.10:9090$1" "${@:2}"; }
charger() { # charger <1 or 0>: and a battery and a temperature, for the dashboard
  printf 'node_power_supply_online{power_supply="AC"} %s\nnode_power_supply_capacity{power_supply="BAT0"} 79\nnode_hwmon_temp_celsius{chip="platform_coretemp_0",sensor="temp1"} 46\n' \
    "$1" >/var/lib/nightshift/metrics/.power
  mv /var/lib/nightshift/metrics/.power /var/lib/nightshift/metrics/power-test.prom
}
wait_post() { # wait_post <number> <seconds>: until Discord's stand-in has that many posts
  local n
  for n in $(seq "$2"); do [ "$(wc -l <"$W/posts" 2>/dev/null || echo 0)" -ge "$1" ] && return 0; sleep 1; done
  return 1
}

live() {
  echo "== live"
  local token code n start panel pw
  trap cleanup EXIT
  # systemd isn't running here. This stands in for it: a restart runs the ExecStart that
  # Debian's unit and our drop-in add up to, as the unit's user. The test says what the
  # charger does, so the machine's own reading is left out.
  mkdir -p "$W/bin"
  cat >"$W/bin/systemctl" <<'SH'
#!/bin/bash
[ "$*" = "restart prometheus-node-exporter.service" ] || exit 0
cmd=$(cat /usr/lib/systemd/system/prometheus-node-exporter.service /etc/systemd/system/prometheus-node-exporter.service.d/*.conf |
  awk '/^\[/ { s = $0 } s == "[Service]" && /^ExecStart=/ { v = substr($0, 11); c = v }  END { print c }')
# shellcheck disable=SC2086
setsid setpriv --reuid=prometheus --regid=prometheus --clear-groups $cmd --no-collector.powersupplyclass >/var/log/node.log 2>&1 &
SH
  chmod +x "$W/bin/systemctl"
  step() { PATH="$W/bin:$PATH" bash "$repo/host/setup/nightshift-setup" "$@" >"$W/out" 2>&1; }

  # The setup steps. ufw's rules are the ones nightshift-setup ufw adds.
  must ufw default deny incoming
  must ufw allow proto tcp from 10.200.1.10 to 10.200.1.1 port 9100 comment 'nightshift: node_exporter for Prometheus'
  # The stand-in for Discord listens on the host, at Alertmanager's egress gateway.
  must ufw allow proto tcp from 10.200.12.0/24 to 10.200.12.1 port 8099
  must ufw --force enable
  if step networks; then ok "nightshift-setup networks makes the networks"; else not_ok "nightshift-setup networks makes the networks" "$(cat "$W/out")"; fi
  if step networks && [ "$(grep -c 'already there' "$W/out")" = 4 ]; then
    ok "... and finds them as they should be the second time"; else not_ok "... and finds them as they should be the second time" "$(cat "$W/out")"; fi
  # One wrong setting each, all else as it should be.
  n='docker network create --label io.nightshift.managed=true --subnet 10.200.2.0/24 --gateway 10.200.2.1'
  for code in "-o com.docker.network.bridge.gateway_mode_ipv4=nat" "--internal -o com.docker.network.bridge.gateway_mode_ipv4=nat" \
    "--internal -o com.docker.network.bridge.gateway_mode_ipv4=isolated -o com.docker.network.bridge.name=lan0"; do
    must docker network rm obs
    # shellcheck disable=SC2086
    must $n $code obs
    if step networks; then not_ok "... but refuses an obs made with: $code"
    else yes_if "... but refuses an obs made with: $code" grep -q 'obs exists with other settings' "$W/out"; fi
  done
  must docker network rm obs
  must step networks

  token=$(printf 'aB3_%.0s' $(seq 17))
  if printf 'https://discord.com/api/webhooks/123456789012345678/%s\n' "$token" | step secrets; then
    ok "nightshift-setup secrets makes the secret files"; else not_ok "nightshift-setup secrets makes the secret files" "$(cat "$W/out")"; fi
  # Discord's stand-in has the same path, on this machine.
  printf 'http://10.200.12.1:8099/api/webhooks/123456789012345678/%s' "$token" >/etc/nightshift/secrets/alertmanager/discord_webhook

  # node_exporter: the real step, which installs Debian's package and checks its output.
  charger 1
  printf 'nightshift_lanblock_loaded 1\n' >/var/lib/nightshift/metrics/lanblock.prom
  chmod 0644 /var/lib/nightshift/metrics/*.prom
  if step node-exporter; then ok "nightshift-setup node-exporter installs and starts it"
  else not_ok "nightshift-setup node-exporter installs and starts it" "$(tail -5 "$W/out"; tail -5 /var/log/node.log)"; return; fi
  no_if "... finding the charger's reading" grep -q "OnBattery can't fire" "$W/out"

  # What the host's process list shows while the health checks run every 2 seconds.
  (while :; do ps -ww -eo args; sleep 0.05; done) >"$W/ps" 2>/dev/null &
  ps_pid=$!
  start=$SECONDS
  if compose up -d --wait --wait-timeout 180 >"$W/out" 2>&1; then ok "the stack starts, and every health check passes ($((SECONDS - start)) s)"
  else
    kill "$ps_pid"
    not_ok "the stack starts, and every health check passes" "$(tail -5 "$W/out"; compose ps; compose logs --tail 15)"
    return
  fi
  kill "$ps_pid"
  yes_if "the process list shows the health checks" sh -c "grep -q 'promtool check ready' $W/ps && grep -q 'amtool alert query' $W/ps"
  for n in prometheus/password alertmanager/password grafana/admin_password alertmanager/discord_webhook; do
    pw=$(cat "/etc/nightshift/secrets/$n")
    no_if "... and never $n" grep -qF -e "$pw" -e "$(printf 'nightshift:%s' "$pw" | base64 -w0)" "$W/ps"
  done

  # Who can reach what.
  for n in $(seq 45); do
    [ "$(prom /api/v1/targets 2>/dev/null | jq '[.data.activeTargets[] | select(.health == "up")] | length')" = 3 ] && break
    sleep 1
  done
  same "Prometheus reads node_exporter, itself and Alertmanager" "alertmanager up, node up, prometheus up" \
    "$(prom /api/v1/targets | jq -r '[.data.activeTargets[] | "\(.labels.job) \(.health)"] | sort | join(", ")')"
  code='curl -s -o /dev/null -w %{http_code} --max-time 5'
  same "Prometheus wants a password" 401 "$(in_c grafana $code http://10.200.2.10:9090/api/v1/query?query=up)"
  same "... and so does Alertmanager" 401 "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1:9093/api/v2/alerts)"
  no_if "Prometheus doesn't listen on the probe network" in_c prometheus wget -T 5 -O /dev/null http://10.200.1.10:9090/-/ready
  in_c prometheus wget -T 5 -O /dev/null http://10.200.1.10:9090/-/ready >"$W/out" 2>&1
  yes_if "... the connection is refused" grep -qi 'refused' "$W/out"
  in_c prometheus wget -T 5 -O /dev/null http://10.200.2.10:9090/-/ready >"$W/out" 2>&1
  yes_if "... while on obs it asks for a password" grep -q '401' "$W/out"
  same "Prometheus keeps 30 days or 2 GB" "30d or 2GiB" "$(prom /api/v1/status/runtimeinfo | jq -r .data.storageRetention)"
  no_if "... and can't reach the internet" in_c prometheus wget -q -T 5 -O /dev/null http://1.1.1.1
  yes_if "... though Alertmanager can, which Discord needs" in_c alertmanager wget -q -T 10 -O /dev/null http://1.1.1.1
  no_if "node_exporter doesn't answer Grafana's network" in_c grafana curl -fsS --max-time 5 -o /dev/null http://10.200.7.1:9100/metrics
  same "the published ports are on 127.0.0.1 only" "127.0.0.1:3000 127.0.0.1:9093" \
    "$(ss -Hltn | awk '$4 ~ /:(3000|9090|9093)$/ { print $4 }' | sort -u | xargs)"
  no_if "... Prometheus's admin API is off" prom /api/v1/admin/tsdb/snapshot -X POST
  no_if "... and so is its lifecycle API" prom /-/reload -X POST

  # Every rule has the design's five labels and fixed sentences.
  prom /api/v1/rules >"$W/rules.json"
  yes_if "every rule sets the five labels, from the design's lists" jq -e '[.data.groups[].rules[].labels] | length == 6 and all(.[];
    .stack == "host" and (.severity | IN("critical","warning")) and (.scope | IN("internal","public")) and (.category | IN("host","site-down")) and (.investigate | IN("true","false")))' "$W/rules.json"
  yes_if "... and a summary and an all-clear with nothing filled in" jq -e '[.data.groups[].rules[].annotations] | all((.summary | length > 20) and (.resolved | length > 10) and (tostring | test("[{][{]") | not))' "$W/rules.json"
  same "nothing fires while the charger is in" 0 "$(prom '/api/v1/alerts' | jq '[.data.alerts[] | select(.labels.alertname == "OnBattery")] | length')"

  # Grafana.
  as_admin() { printf 'user = "admin:%s"\n' "$1" | curl -fsS --max-time 10 -K - "http://127.0.0.1:3000$2" "${@:3}"; }
  g() { as_admin "$(cat /etc/nightshift/secrets/grafana/admin_password)" "$@"; }
  no_if "Grafana refuses the default password" as_admin admin /api/org
  no_if "... and a visitor without one" curl -fsS --max-time 10 http://127.0.0.1:3000/api/search
  yes_if "... and takes the one secrets made" g /api/org
  yes_if "Grafana reaches Prometheus with its password" g /api/datasources/uid/prometheus/health
  g /api/dashboards/uid/server >"$W/dash.json"
  yes_if "the dashboard is there, and can't be edited by hand" jq -e '.dashboard.panels | length == 11' "$W/dash.json"
  yes_if "... (provisioned from the repo)" jq -e .meta.provisioned "$W/dash.json"
  # What Grafana really uses, not only what compose.yml says. It reaches the internet, so
  # these settings are what keeps it from fetching or reporting anything.
  g /api/admin/settings >"$W/settings.json"
  while read -r n pw; do
    same "Grafana's own settings: $n" "$pw" "$(jq -r --arg s "${n%/*}" --arg k "${n##*/}" '.[$s][$k]' "$W/settings.json")"
  done <<'SETTINGS'
users/allow_sign_up false
auth.anonymous/enabled false
snapshots/enabled false
public_dashboards/enabled false
unified_alerting/enabled false
plugins/preinstall_disabled true
analytics/reporting_enabled false
analytics/check_for_updates false
analytics/check_for_plugin_updates false
news/news_feed_enabled false
security/disable_gravatar true
SETTINGS
  # Every query runs and finds something. A container has no disk of its own to show.
  jq -r '.dashboard.panels[] | .title as $t | .targets[] | "\($t)\t\(.expr)"' "$W/dash.json" >"$W/panels"
  while IFS=$'\t' read -r panel n; do
    if ! prom /api/v1/query -G --data-urlencode "query=$n" >"$W/q.json" 2>&1 </dev/null; then not_ok "the panel \"$panel\" has a valid query" "$n"
    elif [[ $panel = "Disk in use" ]] || jq -e '.data.result | length > 0' "$W/q.json" >/dev/null; then ok "the panel \"$panel\" has a valid query"
    else not_ok "the panel \"$panel\" has data" "$n"; fi
  done <"$W/panels"

  # The charger goes. Discord's stand-in isn't up yet, so the first tries fail.
  charger 0
  start=$SECONDS
  for n in $(seq 150); do compose logs alertmanager 2>/dev/null | grep -q 'refused\|Notify attempt failed' && break; sleep 1; done
  yes_if "Alertmanager says when Discord can't be reached" sh -c "docker compose -f $stack/compose.yml logs alertmanager | grep -qi 'refused'"
  cat >"$W/discord.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers['Content-Length'])).decode()
        with open(sys.argv[1], 'a') as f: f.write(self.path + '\t' + body.replace('\n', ' ') + '\n')
        self.send_response(204); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(('10.200.12.1', 8099), H).serve_forever()
PY
  : >"$W/posts"
  python3 "$W/discord.py" "$W/posts" &
  hook_pid=$!
  if wait_post 1 120; then ok "the alert reaches Discord ($((SECONDS - start)) s after the charger went)"; else not_ok "the alert reaches Discord" "$(compose logs --tail 10 alertmanager)"; return; fi
  sed -n 1p "$W/posts" | cut -f2 >"$W/post.json"
  echo "       $(cat "$W/post.json")"
  same "... at the webhook's own path" "/api/webhooks/123456789012345678/$token" "$(sed -n 1p "$W/posts" | cut -f1 | cut -d'?' -f1)"
  same "... with the alert's name" "Alert: OnBattery" "$(jq -r '.embeds[0].title' "$W/post.json")"
  same "... and its fixed sentence" "The server lost mains power and is running on its battery.|Severity: warning. Stack: host." \
    "$(jq -r '.embeds[0].description' "$W/post.json" | paste -sd'|')"
  no_if "... with no links, addresses or mentions" grep -qE 'http|10\.200|@|instance' "$W/post.json"
  charger 1
  start=$SECONDS
  if wait_post 2 150; then ok "the all-clear follows ($((SECONDS - start)) s after it came back)"; else not_ok "the all-clear follows" "$(compose logs --tail 10 alertmanager)"; return; fi
  sed -n 2p "$W/posts" | cut -f2 >"$W/post.json"
  echo "       $(cat "$W/post.json")"
  same "... saying so" "Resolved: OnBattery|Mains power is back.|Severity: warning. Stack: host." \
    "$(jq -r '.embeds[0] | .title, .description' "$W/post.json" | paste -sd'|')"
  same "... and nothing else was posted" 2 "$(wc -l <"$W/posts")"

  # No secret in a log or in what docker shows.
  # shellcheck disable=SC2046
  { compose logs; docker inspect $(compose ps -q); } >"$W/shown" 2>&1
  same "the logs and settings of all three are there to look through" 3 "$(grep -c '"Path": ' "$W/shown")"
  yes_if "... the failed tries too" grep -qi 'refused' "$W/shown"
  no_if "the webhook is in none of them" grep -qF "$token" "$W/shown"
  for n in prometheus/password alertmanager/password grafana/admin_password; do
    no_if "... nor is $n" grep -qF -- "$(cat "/etc/nightshift/secrets/$n")" "$W/shown"
  done

  # A new admin password for Grafana, with the command the secrets step prints.
  unlink /etc/nightshift/secrets/grafana/admin_password
  must step secrets
  no_if "a new admin password doesn't work in Grafana by itself" g /api/org
  sed -n 's/^  sudo \(cat .*reset-admin-password.*\)$/\1/p' "$W/out" | sed 's/| sudo /| /' >"$W/reset.sh"
  yes_if "... until the printed command runs" bash -e "$W/reset.sh"
  yes_if "... and then it does" g /api/org

  # A restart keeps the data and needs nothing by hand.
  n=$(date +%s)
  must compose down
  must compose up -d --wait --wait-timeout 180
  yes_if "the stack comes back with its data" sh -c "[ \"$(prom "/api/v1/query?query=up&time=$((n - 30))" | jq '.data.result | length')\" = 3 ]"
}

prepare
for s in $sections; do
  case $s in static) static ;; live) live ;; *) echo "unknown section: $s" >&2; exit 1 ;; esac
done
echo
echo "$passed passed, $failed failed"
[ $((passed + failed)) -gt 0 ] && [ "$failed" -eq 0 ]
