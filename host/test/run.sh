#!/bin/bash
# Tests for the host scripts: nightshift-update, nightshift-setup and host/lib.
#
#   sh host/test/in-docker.sh [section...]     the way to run them
#
# It runs as root inside a throwaway Debian 13 container, never on the server.
# Every case uses its own fake root (NS_ROOT), throwaway repositories and keys,
# and stand-ins for the commands that would change the system (systemctl, apt-get,
# ufw, sshd and so on). The systemctl stand-in runs the installed units' own
# ExecStart and ExecReload lines inside the fake root. nft is real, inside the
# container's own network namespace. Sections: conf, update, setup (all of them
# when none is named).
set -u
src=$(cd "$(dirname "$0")/../.." && pwd)
# Only in a throwaway container started by in-docker.sh: these tests load and
# delete nftables tables and add a user.
if [ ! -f /.dockerenv ] || [ "${NS_HOST_TEST-}" != container ]; then
  echo "run.sh: this runs only inside a throwaway container: sh host/test/in-docker.sh" >&2
  exit 1
fi
if nft list table inet nightshift >/dev/null 2>&1; then
  echo "run.sh: this network namespace already has a nightshift table, so it isn't a throwaway container's." >&2
  exit 1
fi
[ "$(id -u)" = 0 ] || { echo "run.sh: needs root in the container" >&2; exit 1; }

sections=$*
want() {
  [ -z "$sections" ] && return 0
  local s
  for s in $sections; do [ "$s" = "$1" ] && return 0; done
  return 1
}

W=$(mktemp -d)
trap 'rm -rf "$W"; nft delete table inet nightshift 2>/dev/null; nft delete table inet probetest 2>/dev/null' EXIT
export HOME=$W/home GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$W/gitconfig
mkdir -p "$HOME"
cat >"$GIT_CONFIG_GLOBAL" <<'EOF'
[user]
	name = Test User
	email = test@example.com
[init]
	defaultBranch = release
[advice]
	detachedHead = false
[gpg]
	format = ssh
[commit]
	gpgsign = false
EOF

passed=0 failed=0
ok() { passed=$((passed + 1)); echo "ok   - $1"; }
not_ok() {
  failed=$((failed + 1))
  echo "FAIL - $1"
  sed 's/^/       | /' "$W/out" 2>/dev/null | tail -15
}
# check <label> <want exit: 0 or 1> [text the output must contain]
check() {
  local label=$1 want=$2 text=${3-}
  if { [ "$want" = 0 ] && [ "$rc" = 0 ]; } || { [ "$want" = 1 ] && [ "$rc" != 0 ]; }; then
    if [ -z "$text" ] || grep -qF -- "$text" "$W/out"; then ok "$label"; return; fi
  fi
  not_ok "$label (exit $rc)"
}
# said <label> <text>: the last run's output contains the text.
said() { if grep -qF -- "$2" "$W/out"; then ok "$1"; else not_ok "$1"; fi; }
not_said() { if grep -qF -- "$2" "$W/out"; then not_ok "$1"; else ok "$1"; fi; }
# yes_if <label> <command...>: passes when the command succeeds.
yes_if() {
  local label=$1
  shift
  if "$@" >/dev/null 2>&1; then ok "$label"; else not_ok "$label"; fi
}
no_if() {
  local label=$1
  shift
  if "$@" >/dev/null 2>&1; then not_ok "$label"; else ok "$label"; fi
}
must() { "$@" >/dev/null 2>&1 || { echo "setup failed: $*" >&2; exit 1; }; }

# Stand-ins: each records its arguments in $CALLS and exits 0, unless the test
# sets STUB_<NAME>_EXIT. A few print what the scripts read back.
STUB=$W/stub
mkdir -p "$STUB"
for cmd in systemctl apt-get ufw sshd sysctl systemd-tmpfiles tlp docker curl ss ip; do
  cat >"$STUB/$cmd" <<'EOF'
#!/bin/bash
name=${0##*/}
printf '%s %s\n' "$name" "$*" >>"$CALLS"
var=STUB_${name//-/_}_EXIT
var=${var^^}
# run_unit <unit> <Exec key>: runs that unit's lines from the fake root, with its
# /etc/ and /usr/local/ paths moved into the fake root. Like systemd, a reload of a
# unit with no ExecReload fails.
run_unit() {
  local f="$NS_ROOT/etc/systemd/system/$1" line cmd ran=0
  [ -f "$f" ] || return 0
  while IFS= read -r line; do
    case $line in "$2="*) ;; *) continue ;; esac
    cmd=${line#*=}
    cmd=${cmd//\/etc\//$NS_ROOT/etc/}
    cmd=${cmd//\/usr\/local\//$NS_ROOT/usr/local/}
    bash -c "$cmd" || exit 1
    ran=1
  done <"$f"
  if [ "$2" = ExecReload ] && [ "$ran" = 0 ]; then echo "Job type reload is not applicable for unit $1." >&2; exit 1; fi
}
# sshd_effective: what sshd -T would print for the fake root's drop-in, with keys
# in lower case and one allowusers line per user.
sshd_effective() {
  local f="$NS_ROOT/etc/ssh/sshd_config.d/10-nightshift.conf" key rest u
  echo "port 22"
  [ -f "$f" ] || return 0
  while read -r key rest; do
    case $key in '' | '#'*) continue ;; esac
    key=${key,,}
    if [ "$key" = allowusers ]; then for u in $rest; do echo "allowusers $u"; done
    else echo "$key ${rest,,}"; fi
  done <"$f"
}
case "$name $*" in
  "systemctl is-enabled"*) echo "${STUB_NFT_SERVICE:-disabled}" ;;
  "systemctl is-active"*) exit "${STUB_ACTIVE_EXIT:-3}" ;;
  "systemctl daemon-reload"*)
    if [ -e "$NS_ROOT/run/nightshift/deploy/deploy.frozen" ]; then echo "frozen during daemon-reload" >>"$CALLS"; fi ;;
  "systemctl start "*) shift; for u in "$@"; do run_unit "$u" ExecStart; done ;;
  "systemctl reload "*) shift; for u in "$@"; do run_unit "$u" ExecReload; done ;;
  "ss "*) cat "${STUB_SS_FILE:-/dev/null}" ;;
  "ufw show added"*) cat "${STUB_UFW_ADDED:-/dev/null}" ;;
  "sshd -T -C "*)
    # With a connection given, Match blocks count: a test can supply what they add.
    if [ -n "${STUB_SSHD_T_MATCH-}" ]; then cat "$STUB_SSHD_T_MATCH"
    elif [ -n "${STUB_SSHD_T-}" ]; then cat "$STUB_SSHD_T"; else sshd_effective; fi ;;
  "sshd -T"*)
    if [ -n "${STUB_SSHD_T-}" ]; then cat "$STUB_SSHD_T"; else sshd_effective; fi ;;
  "curl "*"127.0.0.1:9100"*) cat "${STUB_NODE_METRICS:-/dev/null}" ;;
  "ufw status verbose"*) printf '%s\n' "Status: ${STUB_UFW_STATUS:-active}" "Default: ${STUB_UFW_DEFAULT:-deny} (incoming), allow (outgoing), deny (routed)" ;;
  "apt-get install "*node-exporter*)
    if [ -s "$NS_ROOT/etc/systemd/system/prometheus-node-exporter.service.d/10-nightshift.conf" ]; then echo "options in place at install" >>"$CALLS"; fi ;;
  "curl "*) out=; while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done; cp "$STUB_KEY" "$out" ;;
  "docker info"*) echo "${STUB_LIVE_RESTORE:-true}" ;;
  "docker network inspect "*) [[ " ${STUB_NETWORKS-} " == *" $3 "* ]] || exit 1
    if [ -n "${STUB_NET_DIR-}" ]; then cat "$STUB_NET_DIR/$3"; fi ;;
  "docker run"*)
    if [ -n "${STUB_PROBE_FILE-}" ]; then cat "$STUB_PROBE_FILE"; else
      # Run the probe script itself, here: everything after the image name.
      while [ $# -gt 0 ] && [[ $1 != debian@* ]]; do shift; done
      shift
      "$@"
    fi ;;
  "ip -4 route"*) echo "default via ${STUB_ROUTER:-192.0.2.1} dev eth0" ;;
  "ip -4 -o addr"*) printf '%s\n' "1: lo inet 127.0.0.1/8 scope host lo" "2: eth0 inet 192.0.2.50/24 scope global eth0" ;;
esac
exit "${!var:-0}"
EOF
  chmod +x "$STUB/$cmd"
done
export CALLS=$W/calls
called() { if grep -qxF -- "$2" "$CALLS"; then ok "$1"; else not_ok "$1"; fi; }
called_like() { if grep -qF -- "$2" "$CALLS"; then ok "$1"; else not_ok "$1"; fi; }
not_called() { if grep -qF -- "$2" "$CALLS"; then not_ok "$1"; else ok "$1"; fi; }

# Throwaway SSH keys: one allowed signer and one stranger.
ssh-keygen -q -t ed25519 -N '' -C signer -f "$W/key" </dev/null || exit 1
ssh-keygen -q -t ed25519 -N '' -C stranger -f "$W/stranger" </dev/null || exit 1

# ---------------------------------------------------------------- conf
if want conf; then
  echo "== conf: host/lib/conf.sh"
  # shellcheck source=../lib/conf.sh
  . "$src/host/lib/conf.sh"
  cf=$W/test.conf
  load() { (conf_load "$cf" 'NAME=[a-z]+' "LAN=$CONF_CIDR4" '?OPT=[0-9]+' && echo "NAME=$NAME LAN=$LAN OPT=[$OPT]") >"$W/out" 2>&1; rc=$?; }
  # shellcheck disable=SC2059
  conf() { printf "$@" >"$cf"; chmod 0644 "$cf"; chown root:root "$cf"; }
  conf '# a comment\n\nNAME=abc\nLAN=192.0.2.0/24\n'; load
  check "a valid file sets each key, and a missing optional key is empty" 0 "NAME=abc LAN=192.0.2.0/24 OPT=[]"
  conf 'NAME=abc\r\nLAN=192.0.2.0/24\r\nOPT=7\r\n'; load
  check "CRLF line ends are accepted" 0 "OPT=[7]"
  conf 'NAME=abc\nLAN=192.0.2.0/24\nOPT=\n'; load
  check "an optional key may be left empty, as the example files ship" 0 "OPT=[]"
  conf 'NAME=abc\nLAN=192.0.2.0/24\nOPT=9'; load
  check "a last line without a newline still counts" 0 "OPT=[9]"
  conf 'NAME=abc\nLAN=192.0.2.0/24\nOPT=abc\n'; load
  check "an optional key with a value that doesn't match is refused" 1 "OPT has a value that isn't allowed"
  conf 'NAME=\nLAN=192.0.2.0/24\n'; load
  check "a required key may not be left empty" 1 "value that isn't allowed"
  conf 'NAME=abc\nLAN=192.0.2.0/24\nOTHER=1\n'; load
  check "an unknown key is refused" 1 "unknown key OTHER"
  conf 'NAME=abc\nNAME=def\nLAN=192.0.2.0/24\n'; load
  check "a key set twice is refused" 1 "set twice"
  conf 'LAN=192.0.2.0/24\n'; load
  check "a missing required key is refused" 1 "NAME is missing"
  rm -f "$W/pwned"
  conf 'NAME=$(touch %s/pwned)\nLAN=192.0.2.0/24\n' "$W"; load
  check "a value with shell in it is refused" 1 "value that isn't allowed"
  conf 'NAME="abc"\nLAN=192.0.2.0/24\n'; load
  check "a quoted value is refused" 1 "value that isn't allowed"
  conf 'NAME=abc\nLAN=192.0.2.0/24 \n'; load
  check "a trailing space is refused" 1 "value that isn't allowed"
  conf 'export NAME=abc\nLAN=192.0.2.0/24\n'; load
  check "a line that isn't KEY=value is refused" 1 "not KEY=value"
  conf 'NAME=abc\nLAN=192.0.2.0/24\n'; chmod 0664 "$cf"; load
  check "a group-writable file is refused" 1 "not be writable"
  conf 'NAME=abc\nLAN=192.0.2.0/24\n'; chmod 0646 "$cf"; load
  check "a file others can write is refused" 1 "not be writable"
  conf 'NAME=abc\nLAN=192.0.2.0/24\n'; chown nobody "$cf"; load
  check "a file root doesn't own is refused" 1 "owned by root"
  rm -f "$cf"; load
  check "a missing file is refused" 1 "is missing"
  # A value is stored as text, never run, even when the pattern lets anything in.
  rm -f "$W/pwned"
  conf 'ANY=$(touch %s/pwned) `id` "q"\n' "$W"
  (conf_load "$cf" 'ANY=.*' && printf '%s\n' "$ANY") >"$W/out" 2>&1; rc=$?
  check "a value is kept as text, not run" 0 "\$(touch $W/pwned) \`id\` \"q\""
  yes_if "... and nothing in it ran" test ! -e "$W/pwned"
  # Every pattern is anchored as a whole, including one with alternatives.
  for v in 1 22; do
    conf "X=$v\n"; (conf_load "$cf" 'X=1|22') >"$W/out" 2>&1; rc=$?
    check "X=$v matches the pattern 1|22" 0
  done
  for v in 1x 223 x22; do
    conf "X=$v\n"; (conf_load "$cf" 'X=1|22') >"$W/out" 2>&1; rc=$?
    check "X=$v doesn't match the pattern 1|22" 1 "value that isn't allowed"
  done
  yes_if "192.0.2.77 is in 192.0.2.0/24" ipv4_in_cidr 192.0.2.77 192.0.2.0/24
  yes_if "198.51.100.1 is not in 192.0.2.0/24" bash -c ". '$src/host/lib/conf.sh'; ! ipv4_in_cidr 198.51.100.1 192.0.2.0/24"
  yes_if "10.200.1.10 is in 10.0.0.0/8" ipv4_in_cidr 10.200.1.10 10.0.0.0/8
  for c in 192.0.2.1/24 192.0.2.0/33 0.0.0.0/0 10.0.0.0/7 192.0.2.0/31 192.0.2.0/32; do
    yes_if "the range $c is refused" bash -c ". '$src/host/lib/conf.sh'; ! cidr4_check $c"
  done
  yes_if "an octet over 255 is refused" bash -c ". '$src/host/lib/conf.sh'; ! ipv4_int 1.2.3.256"
  yes_if "shell after an address is refused" bash -c ". '$src/host/lib/conf.sh'; ! ipv4_int '1.2.3.4\$(id)'"
fi

# ---------------------------------------------------------------- update
# The fixture: a "developer" repo whose release branch plays main, a bare origin
# filled by fetch, and the server's checkout in a fake root seeded at the first
# commit. The host/ tree is this repo's own, with each script's mode from its
# shebang (in-docker.sh checks that git records the same modes).
fixture_host() { # fixture_host <dir>: copies host/ with modes git should record
  cp -r "$src/host" "$1/host"
  find "$1/host" -type f -exec chmod 0644 {} +
  find "$1/host" -type f -exec sh -c 'head -c 2 "$1" | grep -q "#!"' _ {} \; -exec chmod 0755 {} \;
}
fresh() {
  rm -rf "$W/f" && mkdir -p "$W/f"
  R=$W/f/root
  dev=$W/f/dev
  mkdir -p "$R/etc/nightshift" "$R/var/lib/nightshift" "$R/opt"
  must git init -q "$dev"
  fixture_host "$dev"
  printf 'seed\n' >"$dev/README.md"
  must git -C "$dev" add -A
  must git -C "$dev" commit -q -m "seed"
  seed=$(git -C "$dev" rev-parse HEAD)
  must git init -q --bare "$W/f/origin.git"
  publish
  must git clone -q -b main "$W/f/origin.git" "$R/opt/nightshift"
  echo "$seed" >"$R/var/lib/nightshift/update.last"
  printf 'test@example.com namespaces="git" %s\n' "$(cat "$W/key.pub")" >"$R/etc/nightshift/allowed_signers"
  chmod 0644 "$R/etc/nightshift/allowed_signers"
  : >"$CALLS"
  n=0
}
publish() { must git -C "$W/f/origin.git" fetch -q "$dev" "+${1:-release}:refs/heads/main"; }
# release <message> <key|none> [change command]: a feature commit and a --no-ff
# merge into release, signed with the key unless "none"; then publish.
release() {
  local msg=$1 key=$2 change=${3:-}
  n=$((n + 1))
  must git -C "$dev" switch -q -c "f$n" release
  if [ -n "$change" ]; then (cd "$dev" && eval "$change") || { echo "setup failed: $change" >&2; exit 1; }
  else echo "change $n" >>"$dev/README.md"; fi
  must git -C "$dev" add -A
  must git -C "$dev" commit -q -m "feature $n"
  must git -C "$dev" switch -q release
  if [ "$key" = none ]; then
    must git -C "$dev" merge -q --no-ff -m "$msg" "f$n"
  else
    must git -C "$dev" -c user.signingkey="$key" merge -q --no-ff -S -m "$msg" "f$n"
  fi
  new=$(git -C "$dev" rev-parse HEAD)
  publish
}
# update [answer] [args...]: runs the script under test against the fixture.
# (timeout: a broken check that lets git wait on a program fails instead of hanging.)
update() {
  local answer=${1-}
  shift || true
  printf '%s\n' "$answer" | env NS_ROOT="$R" NS_LOCK_WAIT=1 PATH="$STUB:$PATH" \
    timeout 120 bash "$src/host/setup/nightshift-update" "$@" >"$W/out" 2>&1
  rc=$?
}
# snapshot: every file in the fake root except the lock folder and the checkout's
# .git (a fetch always writes there), plus the checkout's HEAD.
snapshot() {
  (cd "$R" && find . \( -path ./run -o -path ./opt/nightshift/.git \) -prune -o -type f -print0 |
    sort -z | xargs -0 sha256sum
    git -C "$R/opt/nightshift" rev-parse HEAD)
}
# unchanged <label>: nothing in the fake root changed since "before".
unchanged() { if [ "$(snapshot)" = "$before" ]; then ok "$1"; else not_ok "$1"; fi; }
last_is() { if [ "$(cat "$R/var/lib/nightshift/update.last")" = "$2" ]; then ok "$1"; else not_ok "$1"; fi; }
head_is() { if [ "$(git -C "$R/opt/nightshift" rev-parse HEAD)" = "$2" ]; then ok "$1"; else not_ok "$1"; fi; }

if want update; then
  echo "== update: host/setup/nightshift-update"
  lib=usr/local/lib/nightshift

  fresh
  update "" --reinstall
  check "the first install (--reinstall at the seeded commit) goes through" 0 "Installed ${seed:0:12} again"
  if [ -x "$R/$lib/setup/nightshift-update" ] && [ -x "$R/$lib/maintenance/lanblock-metric.sh" ] &&
    [ -f "$R/$lib/lib/conf.sh" ] && [ ! -x "$R/$lib/lib/conf.sh" ]; then
    ok "... host/ is in /usr/local/lib/nightshift, scripts 0755 and the rest 0644"
  else not_ok "... host/ is in /usr/local/lib/nightshift, scripts 0755 and the rest 0644"; fi
  if cmp -s "$R/usr/local/sbin/nightshift-update" "$dev/host/setup/nightshift-update" &&
    cmp -s "$R/usr/local/sbin/nightshift-setup" "$dev/host/setup/nightshift-setup" &&
    [ -x "$R/usr/local/sbin/nightshift-setup" ]; then
    ok "... nightshift-update and nightshift-setup are in /usr/local/sbin"
  else not_ok "... nightshift-update and nightshift-setup are in /usr/local/sbin"; fi
  if [ -f "$R/etc/systemd/system/nightshift-lanblock.service" ] &&
    [ -f "$R/etc/systemd/system/nightshift-lanblock-metric.timer" ]; then
    ok "... the units are in /etc/systemd/system"
  else not_ok "... the units are in /etc/systemd/system"; fi
  called "... systemd is reloaded" "systemctl daemon-reload"
  called "... while deploys are frozen" "frozen during daemon-reload"
  if grep -E '^systemctl (enable|start|restart|reload|stop)' "$CALLS" >/dev/null; then not_ok "... but no unit is enabled, started, restarted, reloaded or stopped"
  else ok "... but no unit is enabled, started, restarted, reloaded or stopped"; fi
  last_is "... and update.last stays at the seed" "$seed"
  yes_if "... and the freeze it set is gone" test ! -e "$R/run/nightshift/deploy/deploy.frozen"
  yes_if "... and no half-built copy is left" test ! -e "$R/$lib.new"

  update ""
  check "with nothing new on main, it says so and stops" 0 "Already up to date"
  update "" --reinstall extra
  check "an extra argument is refused" 1 "usage"

  release "Release one" "$W/key" 'echo installed-v2 >host/setup/files/marker; mkdir -p host/extra && printf "[Unit]\n" >host/extra/nightshift-extra.timer; mkdir -p policy stacks/monitoring stacks/platform stacks/edge stacks/postgres && echo policy-change >policy/rule && echo stack-change >stacks/monitoring/compose.yml && echo platform-change >stacks/platform/compose.yml && echo edge-change >stacks/edge/config.yml && echo postgres-change >stacks/postgres/compose.yml'
  before=$(snapshot)
  update "wrong"
  check "a signed release stops at the review gate on a wrong answer" 1 "stopped at the review gate"
  said "... after showing the full diff of host/" "+installed-v2"
  said "... of policy/" "+policy-change"
  said "... and of the monitoring stack" "+stack-change"
  said "... the platform stack" "+platform-change"
  said "... the edge stack" "+edge-change"
  said "... and the postgres stack" "+postgres-change"
  unchanged "... and nothing changed"
  update ""
  check "an empty answer at the review gate installs nothing" 1 "stopped at the review gate"
  unchanged "... and nothing changed"
  env NS_ROOT="$R" NS_LOCK_WAIT=1 PATH="$STUB:$PATH" bash "$src/host/setup/nightshift-update" </dev/null >"$W/out" 2>&1
  rc=$?
  check "no input at all (not a terminal) installs nothing" 1 "stopped at the review gate"
  unchanged "... and nothing changed"
  # A half-built copy left by a crashed run is never swapped in.
  mkdir -p "$R/$lib.new/setup" && echo stale >"$R/$lib.new/setup/stale-file"
  : >"$CALLS"
  update "${new:0:7}"
  check "a signed release installs when the short hash is typed" 0 "Installed ${new:0:12}"
  called "... with deploys frozen while it installs" "frozen during daemon-reload"
  last_is "... update.last moves to it" "$new"
  head_is "... and so does the checkout" "$new"
  if [ -f "$R/$lib/setup/files/marker" ] && [ -f "$R/etc/systemd/system/nightshift-extra.timer" ]; then
    ok "... with its new files and unit installed"
  else not_ok "... with its new files and unit installed"; fi
  yes_if "... and nothing from a crashed run's half-built copy" test ! -e "$R/$lib/setup/stale-file"
  release "Release two" "$W/key" 'git rm -q host/setup/files/marker host/extra/nightshift-extra.timer'
  update "${new:0:7}"
  check "the next release installs too" 0 "Installed"
  if [ ! -e "$R/$lib/setup/files/marker" ] && [ ! -e "$R/etc/systemd/system/nightshift-extra.timer" ]; then
    ok "... and files and units it no longer has are gone"
  else not_ok "... and files and units it no longer has are gone"; fi
  said "... saying which unit went" "Removed nightshift-extra.timer"
  yes_if "... while the units it still has stay" test -f "$R/etc/systemd/system/nightshift-lanblock.service"

  # A release can't hide host/ changes from the review gate with .gitattributes.
  release "Mark host/ as binary" "$W/key" 'printf "host/** -diff\n" >.gitattributes'
  update "wrong"
  said "a release that adds .gitattributes shows it in full at the review gate" "+host/** -diff"
  update "${new:0:7}"
  check "... and installs" 0 "Installed"
  head_is "... so the checkout now has those attributes" "$new"
  release "A host change after that" "$W/key" 'echo visible-change >host/setup/files/marker2'
  update "wrong"
  said "... and later host/ changes still show as text" "+visible-change"

  # The installed nightshift-update can replace itself while it runs: install
  # unlinks first, so the running copy keeps reading the old file.
  fresh
  update "" --reinstall
  release "Grow the script" "$W/key" "{ head -n 1 host/setup/nightshift-update; printf '# %0300d\n' 0; tail -n +2 host/setup/nightshift-update; } >x && mv x host/setup/nightshift-update && chmod 0755 host/setup/nightshift-update"
  printf '%s\n' "${new:0:7}" | env NS_ROOT="$R" NS_LOCK_WAIT=1 PATH="$STUB:$PATH" \
    timeout 120 bash "$R/usr/local/sbin/nightshift-update" >"$W/out" 2>&1
  rc=$?
  check "the installed nightshift-update installs a release that changes itself" 0 "Installed ${new:0:12}"
  last_is "... and update.last moves" "$new"
  yes_if "... and the new copy is in /usr/local/sbin" cmp -s "$R/usr/local/sbin/nightshift-update" "$dev/host/setup/nightshift-update"

  fresh
  release "Unsigned release" none
  before=$(snapshot)
  update "${new:0:7}"
  check "an unsigned release is refused" 1 "needs a good signature"
  not_said "... before the review gate" "Type "
  unchanged "... and nothing changed"

  fresh
  must git -C "$dev" commit -q --allow-empty -m "unsigned work straight on main"
  release "Signed release on top" "$W/key"
  before=$(snapshot)
  update "${new:0:7}"
  check "a signed release can't carry an unsigned first-parent commit before it" 1 "unsigned work straight on main"
  unchanged "... and nothing changed"

  # A release signed with the allowed key whose message was changed afterwards:
  # the key is right, but the signature no longer matches (%G? = B).
  fresh
  release "Signed, then edited" "$W/key"
  edited=$(git -C "$dev" cat-file commit "$new" | sed 's/^Signed, then edited$/Edited after signing/' |
    git -C "$dev" hash-object -t commit -w --stdin)
  if [ "$(git -C "$dev" -c gpg.ssh.allowedSignersFile="$R/etc/nightshift/allowed_signers" \
    log -1 --format=%G? "$edited")" = B ]; then ok "(control) the edited commit's signature is bad"
  else not_ok "(control) the edited commit's signature is bad"; fi
  must git -C "$dev" branch -f edited "$edited"
  publish edited
  before=$(snapshot)
  update "${edited:0:7}"
  check "a release whose signature no longer matches its contents is refused" 1 "needs a good signature"
  unchanged "... and nothing changed"

  # The allowed key, but its allowed_signers entry has expired: git calls the
  # signature U with the key's own fingerprint, so only the G check refuses it.
  fresh
  release "Signed after the key's entry expired" "$W/key"
  printf 'test@example.com valid-before="20000101" %s\n' "$(cat "$W/key.pub")" >"$R/etc/nightshift/allowed_signers"
  key_fp=$(ssh-keygen -lf "$W/key.pub" | awk '{print $2}')
  if [ "$(git -C "$dev" -c gpg.ssh.allowedSignersFile="$R/etc/nightshift/allowed_signers" \
    log -1 --format='%G? %GF' "$new")" = "U $key_fp" ]; then ok "(control) an expired entry gives U with the key's fingerprint"
  else not_ok "(control) an expired entry gives U with the key's fingerprint"; fi
  before=$(snapshot)
  update "${new:0:7}"
  check "a signature from a key whose allowed_signers entry has expired is refused" 1 "needs a good signature"
  unchanged "... and nothing changed"

  fresh
  release "Signed by a stranger" "$W/stranger"
  before=$(snapshot)
  update "${new:0:7}"
  check "a release signed by a key not in allowed_signers is refused" 1 "needs a good signature"
  unchanged "... and nothing changed"

  # A verifier on PATH that calls any signature good, but for a key that isn't the
  # pinned one: only the fingerprint check stops it. -l goes to the real ssh-keygen.
  mkdir -p "$W/vouch"
  real_keygen=$(command -v ssh-keygen)
  cat >"$W/vouch/ssh-keygen" <<EOF
#!/bin/sh
case "\$*" in
  -l*) exec "$real_keygen" "\$@" ;;
  *find-principals*) echo "test@example.com" ;;
  *verify*) cat >/dev/null; echo 'Good "git" signature for test@example.com with ED25519 key SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' ;;
esac
exit 0
EOF
  chmod +x "$W/vouch/ssh-keygen"
  if [ "$(PATH="$W/vouch:$PATH" git -C "$dev" -c gpg.ssh.allowedSignersFile="$R/etc/nightshift/allowed_signers" \
    log -1 --format='%G? %GF' "$new")" = "G SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" ]; then
    ok "(control) that verifier makes git call the stranger's signature G"
  else not_ok "(control) that verifier makes git call the stranger's signature G"; fi
  printf '%s\n' "${new:0:7}" | env NS_ROOT="$R" NS_LOCK_WAIT=1 PATH="$W/vouch:$STUB:$PATH" \
    bash "$src/host/setup/nightshift-update" >"$W/out" 2>&1
  rc=$?
  check "a good signature from a key whose fingerprint isn't in allowed_signers is refused" 1 "needs a good signature"
  said "... although git called it G (so the fingerprint check refused it)" " G Signed by a stranger"
  unchanged "... and nothing changed"

  # OpenPGP and X.509 signatures: git picks the verifier from the armor, and the
  # script pins both programs to false, so neither kind can come out G.
  cat >"$W/fake-gpg" <<EOF
#!/bin/sh
cat >/dev/null
case "\$*" in
  *--verify*)
    touch "$W/ran-gpg-program"
    echo '[GNUPG:] NEWSIG'
    echo '[GNUPG:] GOODSIG 0123456789ABCDEF Test User <test@example.com>'
    echo '[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 2026-11-23 1700000000 0 4 0 22 8 00 0123456789ABCDEF0123456789ABCDEF01234567'
    echo '[GNUPG:] TRUST_ULTIMATE 0 pgp'
    ;;
  *)
    printf '%s\n' "-----BEGIN \${FAKE_ARMOR:-PGP SIGNATURE}-----" fake "-----END \${FAKE_ARMOR:-PGP SIGNATURE}-----"
    printf '\n[GNUPG:] SIG_CREATED D 22 8 00 1700000000 0123456789ABCDEF\n' >&2
    ;;
esac
exit 0
EOF
  chmod +x "$W/fake-gpg"
  # A gpg and gpgsm on PATH that vouch for anything, standing in for a keyring that
  # trusts a key it shouldn't.
  mkdir -p "$W/trusting"
  cp "$W/fake-gpg" "$W/trusting/gpg"
  cp "$W/fake-gpg" "$W/trusting/gpgsm"
  for kind in openpgp x509; do
    if [ "$kind" = x509 ]; then armor="SIGNED MESSAGE" prog=gpg.x509.program; else armor="PGP SIGNATURE" prog=gpg.program; fi
    fresh
    must git -C "$dev" switch -q -c sig release
    echo "$kind" >>"$dev/README.md"
    must git -C "$dev" commit -qam "$kind feature"
    must git -C "$dev" switch -q release
    must env FAKE_ARMOR="$armor" git -C "$dev" -c gpg.format=$kind -c $prog="$W/fake-gpg" \
      -c user.signingkey=FAKEKEYID merge -q --no-ff -S -m "Signed with $kind" sig
    new=$(git -C "$dev" rev-parse HEAD)
    publish
    if [ "$(PATH="$W/trusting:$PATH" git -C "$dev" log -1 --format=%G? "$new")" = G ]; then
      ok "(control) a trusting $kind program on PATH makes git call it G"
    else not_ok "(control) a trusting $kind program on PATH makes git call it G"; fi
    rm -f "$W/ran-gpg-program"
    before=$(snapshot)
    printf '%s\n' "${new:0:7}" | env NS_ROOT="$R" NS_LOCK_WAIT=1 PATH="$W/trusting:$STUB:$PATH" \
      bash "$src/host/setup/nightshift-update" >"$W/out" 2>&1
    rc=$?
    check "a $kind signature is refused, even with a trusting $kind program on PATH" 1 "needs a good signature"
    yes_if "... which never runs" test ! -e "$W/ran-gpg-program"
    unchanged "... and nothing changed"
  done

  # The checkout's own config may hold only what a clone writes: anything else
  # could run a program as root or change what counts as signed.
  # (It exits at once, so a mutant that lets git run it fails fast instead of hanging.)
  cat >"$W/marker-prog" <<EOF
#!/bin/sh
touch "$W/ran-from-config"
exit 1
EOF
  chmod +x "$W/marker-prog"
  for setting in "pager.log=$W/marker-prog" "pager.diff=$W/marker-prog" "core.pager=$W/marker-prog" \
    "core.sshCommand=$W/marker-prog" "remote.origin.uploadpack=$W/marker-prog" "protocol.ext.allow=always" \
    "core.fsmonitor=$W/marker-prog" "core.hooksPath=$W" "gpg.ssh.program=$W/marker-prog" \
    "gpg.ssh.allowedSignersFile=$W/repo-signers" "gpg.program=$W/marker-prog" "filter.x.smudge=$W/marker-prog" \
    "diff.x.textconv=$W/marker-prog" "include.path=$W/other.gitconfig" "credential.helper=$W/marker-prog"; do
    fresh
    release "Signed" "$W/key"
    must git -C "$R/opt/nightshift" config "${setting%%=*}" "${setting#*=}"
    rm -f "$W/ran-from-config"
    before=$(snapshot)
    update "${new:0:7}"
    key=$(printf '%s' "${setting%%=*}" | tr 'A-Z' 'a-z')
    check "a checkout whose own config sets ${setting%%=*} is refused" 1 "own git config sets $key"
    yes_if "... and nothing it names runs" test ! -e "$W/ran-from-config"
    unchanged "... and nothing changed"
  done

  # A remote URL is allowed in the checkout's config, but an ext:: one runs nothing.
  fresh
  release "Signed" "$W/key"
  must git -C "$R/opt/nightshift" config remote.origin.url "ext::sh -c touch\ $W/ran-from-config"
  rm -f "$W/ran-from-config"
  update "${new:0:7}"
  check "an ext:: remote URL is refused at the fetch" 1 "can't fetch main"
  yes_if "... and runs nothing" test ! -e "$W/ran-from-config"

  # The environment sudo could pass in (git's config, objects and protocol
  # variables) can't widen what counts as signed or run a program either.
  fresh
  release "Signed by a stranger" "$W/stranger"
  printf 'test@example.com %s\n' "$(cat "$W/stranger.pub")" >"$W/repo-signers"
  printf '[remote "origin"]\n\tuploadpack = %s\n[gpg "ssh"]\n\tallowedSignersFile = %s\n' \
    "$W/marker-prog" "$W/repo-signers" >"$W/hostile.gitconfig"
  rm -f "$W/ran-from-config"
  before=$(snapshot)
  printf '%s\n' "${new:0:7}" | env NS_ROOT="$R" NS_LOCK_WAIT=1 PATH="$STUB:$PATH" \
    GIT_CONFIG_GLOBAL="$W/hostile.gitconfig" GIT_CONFIG_SYSTEM="$W/hostile.gitconfig" GIT_CONFIG_NOSYSTEM='' \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.uploadpack GIT_CONFIG_VALUE_0="$W/marker-prog" \
    GIT_CONFIG_PARAMETERS="'remote.origin.uploadpack'='$W/marker-prog'" GIT_DIR="$W/f/origin.git" \
    GIT_ALLOW_PROTOCOL=ext GIT_PAGER="$W/marker-prog" GIT_PROXY_COMMAND="$W/marker-prog" \
    timeout 120 bash "$src/host/setup/nightshift-update" >"$W/out" 2>&1
  rc=$?
  check "a hostile git environment can't get a stranger's release in" 1 "needs a good signature"
  yes_if "... or run a program" test ! -e "$W/ran-from-config"
  unchanged "... and nothing changed"
  # GIT_ALLOW_PROTOCOL from the environment would beat the ext:: pin.
  fresh
  release "Signed" "$W/key"
  must git -C "$R/opt/nightshift" config remote.origin.url "ext::sh -c touch\ $W/ran-from-config"
  rm -f "$W/ran-from-config"
  printf '%s\n' "${new:0:7}" | env NS_ROOT="$R" NS_LOCK_WAIT=1 PATH="$STUB:$PATH" GIT_ALLOW_PROTOCOL=ext \
    timeout 120 bash "$src/host/setup/nightshift-update" >"$W/out" 2>&1
  rc=$?
  check "an ext:: remote is refused even with GIT_ALLOW_PROTOCOL=ext in the environment" 1 "can't fetch main"
  yes_if "... and runs nothing" test ! -e "$W/ran-from-config"
  # GIT_WORK_TREE and GIT_INDEX_FILE from the environment could hide local changes.
  fresh
  release "Signed" "$W/key"
  cp -r "$R/opt/nightshift" "$W/clean-copy"
  echo "local edit" >>"$R/opt/nightshift/README.md"
  printf '%s\n' "${new:0:7}" | env NS_ROOT="$R" NS_LOCK_WAIT=1 PATH="$STUB:$PATH" GIT_WORK_TREE="$W/clean-copy" \
    GIT_INDEX_FILE="$W/clean-copy/.git/index" timeout 120 bash "$src/host/setup/nightshift-update" >"$W/out" 2>&1
  rc=$?
  check "local changes are seen even with GIT_WORK_TREE pointing at a clean copy" 1 "local changes"
  rm -rf "$W/clean-copy"

  # Hooks in the checkout never run (core.hooksPath is pinned to /dev/null).
  fresh
  release "Signed" "$W/key"
  for h in post-merge post-checkout reference-transaction pre-merge-commit; do
    printf '#!/bin/sh\ntouch "%s/ran-hook-%s"\n' "$W" "$h" >"$R/opt/nightshift/.git/hooks/$h"
    chmod +x "$R/opt/nightshift/.git/hooks/$h"
  done
  update "${new:0:7}"
  check "an update with hooks in the checkout goes through" 0 "Installed"
  yes_if "... and none of the hooks ran" bash -c "! ls '$W'/ran-hook-* >/dev/null 2>&1"

  # The checkout and its state.
  fresh
  release "Signed" "$W/key"
  printf 'not-a-hash\n' >"$R/var/lib/nightshift/update.last"
  update "${new:0:7}"
  check "a malformed update.last is refused" 1 "one full commit hash"
  printf '0123456789abcdef0123456789abcdef01234567\n' >"$R/var/lib/nightshift/update.last"
  update "${new:0:7}"
  check "an update.last that isn't in the checkout is refused" 1 "is not in"
  rm -f "$R/var/lib/nightshift/update.last"
  update "${new:0:7}"
  check "a missing update.last is refused" 1 "Seed it by hand"
  echo "$seed" >"$R/var/lib/nightshift/update.last"

  must git -C "$R/opt/nightshift" -c user.name=x -c user.email=x@example.com commit -q --allow-empty -m "made on the server"
  update "${new:0:7}"
  check "a checkout that moved away from update.last is refused" 1 "not at update.last"
  update "" --reinstall
  check "... also for --reinstall" 1 "not at update.last"
  must git -C "$R/opt/nightshift" reset -q --hard "$seed"
  must git -C "$R/opt/nightshift" checkout -q --detach "$seed"
  update "${new:0:7}"
  check "a detached checkout is refused" 1 "must be on branch main"
  must git -C "$R/opt/nightshift" checkout -q -b other "$seed"
  update "${new:0:7}"
  check "a checkout on another branch is refused" 1 "must be on branch main"
  must git -C "$R/opt/nightshift" checkout -q main
  echo "local edit" >>"$R/opt/nightshift/README.md"
  update "${new:0:7}"
  check "a checkout with local changes is refused" 1 "local changes"
  must git -C "$R/opt/nightshift" checkout -q -- README.md
  echo "stray" >"$R/opt/nightshift/stray-file"
  update "${new:0:7}"
  check "a checkout with an untracked file is refused" 1 "local changes"
  rm -f "$R/opt/nightshift/stray-file"

  must git -C "$R/opt/nightshift" replace "$seed" "$(git -C "$R/opt/nightshift" commit-tree -m x "$seed^{tree}")"
  update "${new:0:7}"
  check "a checkout with replace refs is refused" 1 "has replace refs"
  git -C "$R/opt/nightshift" for-each-ref --format='%(refname)' refs/replace/ | while read -r r; do git -C "$R/opt/nightshift" update-ref -d "$r"; done
  echo "$seed" >"$R/opt/nightshift/.git/info/grafts"
  update "${new:0:7}"
  check "a checkout with a grafts file is refused" 1 "has a grafts file"
  rm -f "$R/opt/nightshift/.git/info/grafts"
  echo "/nonexistent/objects" >"$R/opt/nightshift/.git/objects/info/alternates"
  update "${new:0:7}"
  check "a checkout that borrows objects (alternates) is refused" 1 "borrows objects"
  rm -f "$R/opt/nightshift/.git/objects/info/alternates"
  echo "$W/f/origin.git" >"$R/opt/nightshift/.git/commondir"
  update "${new:0:7}"
  check "a checkout with a commondir file is refused" 1 "(commondir)"
  rm -f "$R/opt/nightshift/.git/commondir"
  printf '* filter=x\n' >"$R/opt/nightshift/.git/info/attributes"
  update "${new:0:7}"
  check "a checkout with an info/attributes file is refused" 1 "info/attributes"
  rm -f "$R/opt/nightshift/.git/info/attributes"
  update "${new:0:7}"
  check "(control) the same release then installs" 0 "Installed"

  fresh
  rm -rf "$R/opt/nightshift"
  must git clone -q --depth 1 -b main "file://$W/f/origin.git" "$R/opt/nightshift"
  release "Signed" "$W/key"
  update "${new:0:7}"
  check "a shallow checkout is refused" 1 "is a shallow clone"

  # A rewritten main: origin's main no longer contains update.last.
  fresh
  must git -C "$dev" switch -q --orphan other
  printf 'other\n' >"$dev/README.md"
  fixture_host "$dev" 2>/dev/null || true
  must git -C "$dev" add -A
  must git -C "$dev" -c user.signingkey="$W/key" commit -q -S -m "rewritten"
  publish other
  before=$(snapshot)
  update ""
  check "a main that no longer contains update.last is refused" 1 "was rewritten"
  unchanged "... and nothing changed"

  # The signers file.
  fresh
  release "Signed" "$W/key"
  chmod 0664 "$R/etc/nightshift/allowed_signers"
  update "${new:0:7}"
  check "a group-writable allowed_signers is refused" 1 "not writable by group or others"
  chmod 0646 "$R/etc/nightshift/allowed_signers"
  update "${new:0:7}"
  check "an allowed_signers others can write is refused" 1 "not writable by group or others"
  chmod 0644 "$R/etc/nightshift/allowed_signers"
  mv "$R/etc/nightshift/allowed_signers" "$W/signers.aside"
  update "${new:0:7}"
  check "a missing allowed_signers is refused" 1 "allowed_signers is missing"
  mv "$W/signers.aside" "$R/etc/nightshift/allowed_signers"
  printf 'test@example.com ssh-ed25519 not-base64-at-all\n' >"$W/garbled"
  cp "$R/etc/nightshift/allowed_signers" "$W/signers.good"
  cp "$W/garbled" "$R/etc/nightshift/allowed_signers"
  update "${new:0:7}"
  check "a key that can't be read is refused" 1 "can't read a key"
  cp "$W/signers.good" "$R/etc/nightshift/allowed_signers"
  chown nobody "$R/etc/nightshift/allowed_signers"
  update "${new:0:7}"
  check "an allowed_signers that root doesn't own is refused" 1 "must be owned by root"
  chown root "$R/etc/nightshift/allowed_signers"
  printf 'test@example.com cert-authority %s\n' "$(cat "$W/key.pub")" >"$R/etc/nightshift/allowed_signers"
  update "${new:0:7}"
  check "a cert-authority line is refused" 1 "no cert-authority"
  printf '# nobody yet\n' >"$R/etc/nightshift/allowed_signers"
  update "${new:0:7}"
  check "an allowed_signers with no keys is refused" 1 "lists no keys"
  printf 'test@example.com namespaces="git"\n' >"$R/etc/nightshift/allowed_signers"
  update "${new:0:7}"
  check "a line without a key is refused" 1 "without a key"

  # What a release may install.
  fresh
  for unit in nightshift-x.path nightshift-x.socket nightshift-x.mount; do
    fresh
    release "A $unit" "$W/key" "mkdir -p host/x && printf '[Unit]\n' >host/x/$unit"
    update "${new:0:7}"
    check "a unit of another type ($unit) is refused" 1 "must be named nightshift-<name>.service or .timer"
  done
  fresh
  release "A unit with a foreign name" "$W/key" 'mkdir -p host/x && printf "[Unit]\n" >host/x/ssh.service'
  before=$(snapshot)
  update "${new:0:7}"
  check "a unit not named nightshift-* is refused" 1 "must be named nightshift-"
  not_said "... before the review gate" "Type "
  unchanged "... and nothing changed"
  fresh
  release "Two units with one name" "$W/key" 'mkdir -p host/a host/b && printf "x\n" >host/a/nightshift-dup.service && printf "y\n" >host/b/nightshift-dup.service'
  update "${new:0:7}"
  check "two units with the same name are refused" 1 "two units are named"
  fresh
  release "A symlink" "$W/key" 'ln -s /etc/shadow host/setup/files/link'
  update "${new:0:7}"
  check "a symlink under host/ is refused" 1 "regular files only"
  for gone in nightshift-setup nightshift-update; do
    fresh
    release "No $gone" "$W/key" "git rm -q host/setup/$gone"
    update "${new:0:7}"
    # (The script's own line: the review gate's diff of a deleted script would hold the same words.)
    check "a release without $gone is refused" 1 "nightshift-update: host/setup/nightshift-update and nightshift-setup must both exist"
    not_said "... before the review gate" "Type "
  done
  fresh
  release "An odd file name" "$W/key" 'echo x >"host/setup/files/a b"'
  update "${new:0:7}"
  check "a file name with a space under host/ is refused" 1 "unexpected file name"

  # Control characters could make the review gate show one thing while a file does
  # another: refused under host/ and in commit subjects, and shown as ^[ elsewhere.
  fresh
  release "A control character under host/" "$W/key" "printf 'echo ok # \\033[2K\\r# a comment\\n' >host/setup/files/hidden"
  before=$(snapshot)
  update "${new:0:7}"
  check "a host/ file with control characters in it is refused" 1 "host/setup/files/hidden holds bytes that aren't printable ASCII"
  not_said "... before the review gate" "Type "
  unchanged "... and nothing changed"
  fresh
  release "$(printf 'Looks harmless\033[2K\rRelease')" "$W/key"
  update "${new:0:7}"
  check "a commit subject with control characters in it is refused" 1 "author or subject holds control characters"
  not_said "... before the review gate" "Type "
  fresh
  release "A control character outside host/" "$W/key" "mkdir -p stacks/monitoring && printf 'image: x # \\033[2K\\r\\n' >stacks/monitoring/compose.yml"
  update "wrong"
  check "outside host/, the review gate still stops" 1 "stopped at the review gate"
  said "... showing an escape as ^[" "^[[2K"
  said "... and a carriage return as ^M" "^M"
  if grep -q $'\033' "$W/out"; then not_ok "... with no raw escape reaching the terminal"; else ok "... with no raw escape reaching the terminal"; fi

  # A tree entry named ".." under host/ would install outside the library. git
  # won't make one, so the tree is written by hand, with the real host/ beside it
  # so every other check passes, and the release is signed with commit-tree.
  fresh
  evil_blob=$(echo pwned | git -C "$dev" hash-object -w --stdin)
  evil_tree=$(printf '100644 blob %s\tescaped\n' "$evil_blob" | git -C "$dev" mktree)
  git -C "$dev" cat-file tree "$seed:host" >"$W/host.tree"
  bad_host=$(perl -e 'open(F, "<", $ARGV[1]) or die; binmode F; local $/; my $r = <F>; binmode STDOUT;
    print "40000 ..\0" . pack("H*", $ARGV[0]) . $r' "$evil_tree" "$W/host.tree" |
    git -C "$dev" hash-object -t tree --literally -w --stdin)
  bad_root=$(perl -e 'binmode STDOUT; print "40000 host\0" . pack("H*", $ARGV[0])' "$bad_host" |
    git -C "$dev" hash-object -t tree --literally -w --stdin)
  new=$(git -C "$dev" -c user.signingkey="$W/key" commit-tree -S "$bad_root" -p "$seed" -m "Dot-dot" </dev/null)
  must git -C "$dev" branch -f dotdot "$new"
  publish dotdot
  if git -C "$dev" ls-tree -r --name-only "$new" | grep -qx 'host/../escaped'; then ok "(control) the tree lists host/../escaped"
  else not_ok "(control) the tree lists host/../escaped"; fi
  update "${new:0:7}"
  check "a .. entry under host/ is refused" 1 "unexpected file name under host/: host/../escaped"
  yes_if "... and nothing lands outside the library" test ! -e "$R/usr/local/lib/escaped"

  # An object whose content doesn't match its name (swapped on disk) is caught,
  # even when no diff would show it: git fsck re-hashes every object.
  for mode_arg in update reinstall; do
    fresh
    release "Signed" "$W/key"
    s=$R/opt/nightshift/.git/objects
    # Loose objects only (a local clone may already have them loose, hard-linked to
    # the origin's), so one object's file can be swapped.
    if ls "$s"/pack/pack-*.pack >/dev/null 2>&1; then
      mkdir -p "$W/packs" && rm -f "$W/packs"/* && mv "$s"/pack/pack-* "$W/packs/"
      for p in "$W/packs"/*.pack; do git -C "$R/opt/nightshift" unpack-objects -q <"$p"; done
    fi
    x=$(git -C "$R/opt/nightshift" rev-parse "$seed:host/lib/conf.sh")
    y=$(echo 'echo swapped-in' | git -C "$R/opt/nightshift" hash-object -w --stdin)
    [ -f "$s/${x:0:2}/${x:2}" ] || { echo "setup failed: $x isn't a loose object" >&2; exit 1; }
    rm -f "$s/${x:0:2}/${x:2}" && cp "$s/${y:0:2}/${y:2}" "$s/${x:0:2}/${x:2}"
    if [ "$mode_arg" = update ]; then update "${new:0:7}"; else update "" --reinstall; fi
    check "an object swapped on disk is refused ($mode_arg)" 1 "git fsck found damaged"
    if [ -f "$R/usr/local/lib/nightshift/lib/conf.sh" ] && grep -q swapped-in "$R/usr/local/lib/nightshift/lib/conf.sh"; then
      not_ok "... and never installed"
    else ok "... and never installed"; fi
  done

  # The lock folder never follows a symlink.
  fresh
  release "Signed" "$W/key"
  mkdir -p "$R/run/nightshift/deploy"
  ln -s "$R/etc/planted" "$R/run/nightshift/deploy/deploy.frozen"
  update "${new:0:7}"
  check "a symlink in the deploy lock folder is refused" 1 "holds a symlink"
  yes_if "... and nothing is created where it points" test ! -e "$R/etc/planted"
  rm -f "$R/run/nightshift/deploy/deploy.frozen"
  ln -s "$R/etc/planted-lock" "$R/run/nightshift/deploy/deploy.lock"
  update "${new:0:7}"
  check "a symlink in place of deploy.lock is refused" 1 "holds a symlink"
  yes_if "... and nothing is created where it points" test ! -e "$R/etc/planted-lock"
  rm -rf "$R/run/nightshift/deploy"
  mkdir -m 0755 "$W/elsewhere"
  ln -s "$W/elsewhere" "$R/run/nightshift/deploy"
  update "${new:0:7}"
  check "a symlink in place of the lock folder itself is refused" 1 "holds a symlink"
  yes_if "... before anything changes what it points at" test "$(stat -c '%a' "$W/elsewhere")" = 755
  yes_if "... or is created in it" test -z "$(ls -A "$W/elsewhere")"
  rm -rf "$W/elsewhere"

  # update.units lists what an earlier run installed; a name in it that isn't a
  # Nightshift unit is never deleted.
  fresh
  release "Signed" "$W/key"
  mkdir -p "$R/etc/systemd/system" && echo keep >"$R/etc/keep-me"
  printf '%s\n' '../../keep-me' 'nightshift-gone.service' >"$R/var/lib/nightshift/update.units"
  echo stale >"$R/etc/systemd/system/nightshift-gone.service"
  update "${new:0:7}"
  check "an update with an old units list goes through" 0 "Installed"
  yes_if "... and never deletes a listed path outside the unit names" test -f "$R/etc/keep-me"
  yes_if "... while a listed old unit is removed" test ! -e "$R/etc/systemd/system/nightshift-gone.service"

  # A failure while installing leaves update.last and the checkout where they were.
  fresh
  release "Signed" "$W/key"
  printf '%s\n' "${new:0:7}" | env NS_ROOT="$R" NS_LOCK_WAIT=1 PATH="$STUB:$PATH" STUB_SYSTEMCTL_EXIT=1 \
    bash "$src/host/setup/nightshift-update" >"$W/out" 2>&1
  rc=$?
  check "an update whose daemon-reload fails stops" 1
  called "... at the daemon-reload" "systemctl daemon-reload"
  yes_if "... after installing the files" test -f "$R/usr/local/lib/nightshift/setup/nightshift-update"
  last_is "... with update.last where it was" "$seed"
  head_is "... and the checkout too" "$seed"
  update "${new:0:7}"
  check "... and running it again installs" 0 "Installed"

  # The freeze and the lock.
  fresh
  release "Signed" "$W/key"
  mkdir -p "$R/run/nightshift/deploy"
  : >"$R/run/nightshift/deploy/deploy.frozen"
  update "${new:0:7}"
  check "an update with deploys already frozen by hand goes through" 0 "Installed"
  yes_if "... and leaves them frozen" test -e "$R/run/nightshift/deploy/deploy.frozen"
  fresh
  release "Signed" "$W/key"
  update "wrong"
  yes_if "a refused update removes the freeze it set" test ! -e "$R/run/nightshift/deploy/deploy.frozen"
  mkdir -p "$R/run/nightshift/deploy"
  rm -f "$W/holding"
  flock "$R/run/nightshift/deploy/deploy.lock" sh -c "touch '$W/holding'; sleep 5" &
  holder=$!
  for _ in $(seq 50); do [ -e "$W/holding" ] && break; sleep 0.1; done
  started=$(date +%s%N)
  update "${new:0:7}"
  waited=$((($(date +%s%N) - started) / 1000000))
  check "an update waits for the deploy lock, then gives up" 1 "holds the deploy lock"
  yes_if "... after waiting (NS_LOCK_WAIT=1, so about a second)" test "$waited" -ge 900
  wait "$holder"

  # Who may run it.
  fresh
  printf '\n' | env NS_ROOT="$R" PATH="$STUB:$PATH" setpriv --reuid=nobody --regid=nogroup --clear-groups \
    bash "$src/host/setup/nightshift-update" >"$W/out" 2>&1
  rc=$?
  check "it refuses to run without root" 1 "run it as root"
  printf '\n' | env NS_ROOT=relative/path PATH="$STUB:$PATH" bash "$src/host/setup/nightshift-update" >"$W/out" 2>&1
  rc=$?
  check "a relative NS_ROOT is refused" 1 "absolute directory"
  update "" --bogus
  check "an unknown option is refused" 1 "usage"
  printf '\n' | env NS_ROOT="$R" NS_LOCK_WAIT='1;id' PATH="$STUB:$PATH" bash "$src/host/setup/nightshift-update" >"$W/out" 2>&1
  rc=$?
  check "an NS_LOCK_WAIT that isn't a number is refused" 1 "NS_LOCK_WAIT must be"
fi

# ---------------------------------------------------------------- setup
# A fake root with host/ installed as nightshift-update would, the units in place,
# the tmpfiles folders made, and the config files. No nightshift table is loaded.
setup_root() {
  nft delete table inet nightshift 2>/dev/null
  if nft list table inet nightshift >/dev/null 2>&1; then echo "setup failed: a table is still loaded" >&2; exit 1; fi
  rm -rf "$W/s" && mkdir -p "$W/s"
  R=$W/s/root
  mkdir -p "$R/usr/local/lib" "$R/etc/nightshift" "$R/etc/systemd/system" "$R/var/lib/nightshift/metrics"
  fixture_host "$W/s"
  mv "$W/s/host" "$R/usr/local/lib/nightshift"
  cp "$R/usr/local/lib/nightshift/setup/nightshift-lanblock.service" \
    "$R/usr/local/lib/nightshift/maintenance/nightshift-lanblock-metric.service" \
    "$R/usr/local/lib/nightshift/maintenance/nightshift-lanblock-metric.timer" "$R/etc/systemd/system/"
  printf 'ADMIN_USER=nsadmin\nBAT_START_THRESH=75\nBAT_STOP_THRESH=80\nBACKUP_USB_ID=\n' >"$R/etc/nightshift/host.conf"
  printf 'LAN_CIDR=192.0.2.0/24\nLAN_TEST_HOST=\n' >"$R/etc/nightshift/lan.conf"
  chmod 0644 "$R/etc/nightshift/host.conf" "$R/etc/nightshift/lan.conf"
  : >"$CALLS"
}
setup() {
  env NS_ROOT="$R" PATH="$STUB:$PATH" timeout 120 bash "$src/host/setup/nightshift-setup" "$@" >"$W/out" 2>&1
  rc=$?
}
file_has() { if [ -f "$R$2" ] && grep -qF -- "$3" "$R$2"; then ok "$1"; else not_ok "$1"; fi; }
file_lacks() { if [ -f "$R$2" ] && ! grep -qF -- "$3" "$R$2"; then ok "$1"; else not_ok "$1"; fi; }
# in_set <set> <address>: the loaded table's set holds the address.
in_set() { nft get element inet nightshift "$1" "{ $2 }" >/dev/null 2>&1; }

if want setup; then
  echo "== setup: host/setup/nightshift-setup"
  id nsadmin >/dev/null 2>&1 || must useradd -m -d /home/nsadmin nsadmin
  # Docker's real signing key, and a throwaway one with another fingerprint.
  curl -fsSL --proto '=https' https://download.docker.com/linux/debian/gpg -o "$W/docker.asc" ||
    { echo "setup failed: Docker's key" >&2; exit 1; }
  mkdir -m 0700 "$W/gpg-other"
  must env GNUPGHOME="$W/gpg-other" gpg --batch --passphrase '' --quick-gen-key \
    'Other <other@example.invalid>' ed25519 sign never
  GNUPGHOME="$W/gpg-other" gpg --batch --armor --export >"$W/other.asc" 2>/dev/null

  setup_root
  setup tmpfiles basics
  check "tmpfiles and basics run" 0
  file_has "... the tmpfiles config is in place" /etc/tmpfiles.d/nightshift.conf "/var/lib/nightshift/metrics"
  called "... and applied" "systemd-tmpfiles --create $R/etc/tmpfiles.d/nightshift.conf"
  for lid in HandleLidSwitch=ignore HandleLidSwitchExternalPower=ignore HandleLidSwitchDocked=ignore; do
    yes_if "... the lid is ignored: $lid" grep -qxF "$lid" "$R/etc/systemd/logind.conf.d/10-nightshift.conf"
  done
  yes_if "... no core dumps from setuid programs" grep -qxF "fs.suid_dumpable = 0" "$R/etc/sysctl.d/90-nightshift.conf"
  yes_if "... and systemd-coredump would keep nothing" grep -qxF "Storage=none" "$R/etc/systemd/coredump.conf.d/10-nightshift.conf"
  file_has "... the emergency target keeps a shell" /etc/systemd/system/emergency.service.d/10-locked-root.conf "SYSTEMD_SULOGIN_FORCE=1"
  file_has "... and the rescue target too" /etc/systemd/system/rescue.service.d/10-locked-root.conf "SYSTEMD_SULOGIN_FORCE=1"
  file_has "... kernel.panic and no core dumps" /etc/sysctl.d/90-nightshift.conf "kernel.core_pattern = |/bin/false"
  called "... sleep is masked" "systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target"
  called "... the sysctl settings are applied" "sysctl -q -p $R/etc/sysctl.d/90-nightshift.conf"
  not_called "... and logind is never restarted" "systemctl restart systemd-logind"
  # Each tmpfiles line, with its mode, as host-ops.md gives it.
  awk '!/^#/ && NF { $1 = $1; print }' "$R/etc/tmpfiles.d/nightshift.conf" >"$W/tmpfiles"
  for want in 'd /run/nightshift 0755 root root -' 'd /run/nightshift/deploy 0750 root root -' \
    'f /run/nightshift/deploy/deploy.lock 0640 root root -' 'd /run/nightshift/power 0700 root root -' \
    'd /var/lib/nightshift 0755 root root -' 'd /var/lib/nightshift/deploy 0750 root root -' \
    'd /var/lib/nightshift/events 0750 root root -' 'd /var/lib/nightshift/metrics 0755 root root -'; do
    yes_if "tmpfiles: $want" grep -qxF -- "$want" "$W/tmpfiles"
  done
  yes_if "... and nothing else" test "$(wc -l <"$W/tmpfiles")" = 8

  setup bogus
  check "an unknown step is refused" 1 "unknown step"
  env NS_ROOT="$R" PATH="$STUB:$PATH" setpriv --reuid=nobody --regid=nogroup --clear-groups \
    bash "$src/host/setup/nightshift-setup" basics >"$W/out" 2>&1
  rc=$?
  check "it refuses to run without root" 1 "run it as root"

  # ssh
  setup_root
  setup ssh
  check "ssh refuses when ADMIN_USER has no authorized_keys" 1 "lock nsadmin out"
  yes_if "... and writes nothing" test ! -e "$R/etc/ssh/sshd_config.d/10-nightshift.conf"
  mkdir -p "$R/home/nsadmin/.ssh" && : >"$R/home/nsadmin/.ssh/authorized_keys"
  setup ssh
  check "ssh refuses when ADMIN_USER's authorized_keys is empty" 1 "lock nsadmin out"
  yes_if "... and writes nothing" test ! -e "$R/etc/ssh/sshd_config.d/10-nightshift.conf"
  cat "$W/key.pub" >"$R/home/nsadmin/.ssh/authorized_keys"
  : >"$CALLS"
  setup ssh
  check "ssh with a key in place goes through" 0
  printf '%s\n' '# /etc/ssh/sshd_config.d/10-nightshift.conf (nightshift-setup ssh)' 'AllowUsers nsadmin' \
    'AuthenticationMethods publickey' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' \
    'PermitRootLogin no' >"$W/sshd-expected"
  yes_if "... writing exactly the drop-in the design gives" cmp -s "$W/sshd-expected" "$R/etc/ssh/sshd_config.d/10-nightshift.conf"
  called "... after checking sshd's settings for ADMIN_USER from the LAN" "sshd -T -C user=nsadmin,host=lan-check,addr=192.0.2.1"
  # One case per setting sshd must really use: another file overriding it stops the step.
  good='permitrootlogin no|passwordauthentication no|kbdinteractiveauthentication no|authenticationmethods publickey|allowusers nsadmin'
  for bad in 'permitrootlogin yes' 'passwordauthentication yes' 'kbdinteractiveauthentication yes' \
    'authenticationmethods any' 'allowusers someone'; do
    printf '%s\n' "$good" | tr '|' '\n' | sed "s/^${bad%% *} .*/$bad/" >"$W/sshd-override"
    printf 'old settings\n' >"$R/etc/ssh/sshd_config.d/10-nightshift.conf"
    : >"$CALLS"
    STUB_SSHD_T=$W/sshd-override setup ssh
    check "when another sshd file makes it \"$bad\", ssh stops" 1 "another sshd setting overrides it"
    file_has "... with the old drop-in back" /etc/ssh/sshd_config.d/10-nightshift.conf "old settings"
    not_called "... and ssh isn't reloaded" "systemctl reload ssh"
  done
  # A Match block that turns password logins back on for LAN connections shows only
  # when sshd is asked about such a connection.
  printf '%s\n' "$good" | tr '|' '\n' | sed 's/^passwordauthentication .*/passwordauthentication yes/' >"$W/sshd-match"
  rm -f "$R/etc/ssh/sshd_config.d/10-nightshift.conf"
  STUB_SSHD_T_MATCH=$W/sshd-match setup ssh
  check "when a Match block turns password logins back on for the LAN, ssh stops" 1 "\"passwordauthentication no\""
  yes_if "... and leaves no drop-in" test ! -e "$R/etc/ssh/sshd_config.d/10-nightshift.conf"
  setup ssh
  called "... and reloads ssh" "systemctl reload ssh"
  : >"$CALLS"
  rm -f "$R/etc/ssh/sshd_config.d/10-nightshift.conf"
  STUB_SSHD_EXIT=1 setup ssh
  check "when sshd -t refuses the settings and there was no drop-in before, ssh stops" 1 "the old ones are back"
  yes_if "... and leaves no drop-in" test ! -e "$R/etc/ssh/sshd_config.d/10-nightshift.conf"
  printf 'old settings\n' >"$R/etc/ssh/sshd_config.d/10-nightshift.conf"
  STUB_SSHD_EXIT=1 setup ssh
  check "when sshd -t refuses the new settings, ssh stops" 1 "the old ones are back"
  file_has "... the old drop-in is back" /etc/ssh/sshd_config.d/10-nightshift.conf "old settings"
  not_called "... and ssh isn't reloaded" "systemctl reload ssh"
  printf '%s\n' 'permitrootlogin no' 'passwordauthentication yes' 'kbdinteractiveauthentication no' \
    'authenticationmethods publickey' 'allowusers nsadmin' >"$W/sshd-pw"
  # Settings for connections that aren't from the LAN (a tailnet later) count too.
  printf '%s\n' "$good" | tr '|' '\n' >"$W/sshd-good"
  : >"$CALLS"
  STUB_SSHD_T=$W/sshd-pw STUB_SSHD_T_MATCH=$W/sshd-good setup ssh
  check "when password logins are on in general but off for the LAN, ssh still stops" 1 "\"passwordauthentication no\""
  not_called "... and ssh isn't reloaded" "systemctl reload ssh"
  STUB_SSHD_T=$W/sshd-pw setup ssh
  check "when another sshd file turns password logins back on, ssh stops" 1 "\"passwordauthentication no\""
  file_has "... with the old drop-in back" /etc/ssh/sshd_config.d/10-nightshift.conf "old settings"
  printf '%s\n' 'permitrootlogin no' 'passwordauthentication no' 'kbdinteractiveauthentication no' \
    'authenticationmethods publickey' 'allowusers nsadmin' 'allowusers someone' >"$W/sshd-two"
  STUB_SSHD_T=$W/sshd-two setup ssh
  check "when another sshd file lets a second account in, ssh stops" 1 "AllowUsers nsadmin alone"
  not_called "... and ssh isn't reloaded" "systemctl reload ssh"
  printf 'ADMIN_USER=ghost\nBAT_START_THRESH=75\nBAT_STOP_THRESH=80\n' >"$R/etc/nightshift/host.conf"
  setup ssh
  check "an ADMIN_USER that doesn't exist is refused" 1 "doesn't exist"
  printf 'ADMIN_USER=root;id\nBAT_START_THRESH=75\nBAT_STOP_THRESH=80\n' >"$R/etc/nightshift/host.conf"
  setup ssh
  check "an ADMIN_USER with shell in it is refused" 1 "value that isn't allowed"
  printf 'ADMIN_USER=root\nBAT_START_THRESH=75\nBAT_STOP_THRESH=80\n' >"$R/etc/nightshift/host.conf"
  setup ssh
  check "ADMIN_USER=root is refused, since root can't log in over SSH" 1 "ADMIN_USER can't be root"

  # ufw
  setup_root
  printf '%s\n' '0 0 192.0.2.50:22 192.0.2.77:51000' '0 0 [::ffff:192.0.2.50]:22 [::ffff:192.0.2.78]:51001' >"$W/ss-lan"
  printf '%s\n' "ufw allow proto tcp from 192.0.2.0/24 to any port 22 comment 'nightshift: SSH from the LAN'" >"$W/ufw-same"
  STUB_SS_FILE=$W/ss-lan STUB_UFW_ADDED=$W/ufw-same setup ufw
  yes_if "... adding exactly two allow rules" test "$(grep -c '^ufw allow' "$CALLS")" = 2
  check "ufw goes through when every SSH connection comes from the LAN" 0
  called "... after listing the SSH connections on port 22" "ss -Htn state established ( sport = :22 )"
  called "... denying incoming by default" "ufw default deny incoming"
  called "... allowing SSH from LAN_CIDR only" "ufw allow proto tcp from 192.0.2.0/24 to any port 22 comment nightshift: SSH from the LAN"
  called "... allowing node_exporter only from Prometheus's probe address" "ufw allow proto tcp from 10.200.1.10 to 10.200.1.1 port 9100 comment nightshift: node_exporter for Prometheus"
  called "... and enabling it" "ufw --force enable"
  setup_root
  printf '%s\n' '0 0 192.0.2.50:22 192.0.2.77:51000' '0 0 192.0.2.50:22 203.0.113.9:51002' >"$W/ss-out"
  STUB_SS_FILE=$W/ss-out setup ufw
  check "ufw refuses while an SSH connection comes from outside LAN_CIDR" 1 "203.0.113.9 is outside LAN_CIDR"
  not_called "... before any ufw change" "ufw default"
  setup_root
  printf '%s\n' '0 0 [2001:db8::50]:22 [2001:db8::9]:51003' >"$W/ss-v6"
  STUB_SS_FILE=$W/ss-v6 setup ufw
  check "ufw refuses while an SSH connection comes over IPv6" 1 "outside LAN_CIDR"
  setup_root
  STUB_SS_EXIT=1 setup ufw
  check "ufw stops when it can't list the SSH connections" 1 "can't list SSH connections"
  not_called "... before any ufw change" "ufw default"
  setup_root
  printf '%s\n' "ufw allow proto tcp from 198.51.100.0/24 to any port 22 comment 'nightshift: SSH from the LAN'" >"$W/ufw-old"
  STUB_UFW_ADDED=$W/ufw-old setup ufw
  check "ufw refuses while an SSH rule from an older LAN_CIDR is still there" 1 "older LAN_CIDR"
  not_called "... before any ufw change" "ufw default"
  for other in 'ufw allow 22/tcp' 'ufw allow OpenSSH' 'ufw allow ssh' 'ufw allow from 203.0.113.0/24 to any port 22 proto tcp' 'ufw allow 22'; do
    setup_root
    printf '%s\n' "Added user rules (see 'ufw status' for running firewall):" "$other" >"$W/ufw-other"
    STUB_UFW_ADDED=$W/ufw-other setup ufw
    check "ufw refuses while an SSH rule it didn't add is there ($other)" 1 "an SSH rule Nightshift didn't add"
    not_called "... before any ufw change" "ufw default"
  done
  setup_root
  printf '%s\n' "Added user rules (see 'ufw status' for running firewall):" \
    "ufw allow from 192.0.2.0/24 to any port 22 proto tcp comment 'nightshift: SSH from the LAN'" \
    "ufw allow from 10.200.1.10 to 10.200.1.1 port 9100 proto tcp comment 'nightshift: node_exporter for Prometheus'" \
    'ufw allow 2222/tcp' 'ufw allow 220' >"$W/ufw-ours"
  STUB_UFW_ADDED=$W/ufw-ours setup ufw
  check "(control) its own rules, and ports that only start with 22, don't count" 0
  setup_root
  printf 'LAN_CIDR=192.0.2.1/24\n' >"$R/etc/nightshift/lan.conf"
  setup ufw
  check "a LAN_CIDR with host bits set is refused" 1 "network address"
  # Every range in the LAN block's docker4 set, read from lanblock.nft itself, is
  # refused as a LAN, so the two lists can't drift apart.
  for overlap in 10.200.0.0/16 10.0.0.0/8 10.199.1.0/24 10.201.5.0/24 \
    $(sed -n 's/.*set docker4 .*elements = { \([^}]*\) }.*/\1/p' "$src/host/setup/files/lanblock.nft" | tr -d ','); do
    setup_root
    printf 'LAN_CIDR=%s\n' "$overlap" >"$R/etc/nightshift/lan.conf"
    setup ufw
    check "a LAN_CIDR of $overlap, which overlaps Docker's ranges, is refused" 1 "overlaps Docker's range"
  done

  # tlp and upgrades
  setup_root
  setup tlp upgrades
  check "tlp and upgrades run" 0
  yes_if "... TLP's start threshold comes from host.conf" grep -qxF "START_CHARGE_THRESH_BAT0=75" "$R/etc/tlp.d/10-nightshift.conf"
  yes_if "... and its stop threshold" grep -qxF "STOP_CHARGE_THRESH_BAT0=80" "$R/etc/tlp.d/10-nightshift.conf"
  file_lacks "... with no USB denylist without a backup drive" /etc/tlp.d/10-nightshift.conf "USB_DENYLIST"
  file_has "... unattended-upgrades never reboots" /etc/apt/apt.conf.d/52nightshift-unattended 'Automatic-Reboot "false"'
  for pair in 80:75 80:80; do
    printf 'ADMIN_USER=nsadmin\nBAT_START_THRESH=%s\nBAT_STOP_THRESH=%s\n' "${pair%:*}" "${pair#*:}" >"$R/etc/nightshift/host.conf"
    setup tlp
    check "TLP thresholds start ${pair%:*}, stop ${pair#*:} are refused" 1 "must be below"
  done
  printf 'ADMIN_USER=nsadmin\nBAT_START_THRESH=75\nBAT_STOP_THRESH=8x\n' >"$R/etc/nightshift/host.conf"
  setup tlp
  check "a threshold that isn't a number is refused" 1 "value that isn't allowed"
  printf 'ADMIN_USER=nsadmin\nBAT_START_THRESH=70\nBAT_STOP_THRESH=80\nBACKUP_USB_ID=abcd:1234\n' >"$R/etc/nightshift/host.conf"
  setup tlp
  file_has "a backup drive's ID goes on TLP's USB denylist" /etc/tlp.d/10-nightshift.conf 'USB_DENYLIST="abcd:1234"'

  # watchdog
  setup_root
  setup watchdog
  check "without a hardware watchdog, the step skips" 0 "skipped"
  yes_if "... and writes nothing" test ! -e "$R/etc/systemd/system.conf.d/10-nightshift-watchdog.conf"
  not_called "... or re-executes systemd" "systemctl daemon-reexec"
  mkdir -p "$R/sys/class/watchdog/watchdog0"
  : >"$CALLS"
  setup watchdog
  file_has "with one, systemd pets it" /etc/systemd/system.conf.d/10-nightshift-watchdog.conf "RuntimeWatchdogSec=30s"
  called "... after a re-exec" "systemctl daemon-reexec"

  # lanblock: real nft, in the container's own network namespace. The systemctl
  # stand-in runs the installed units' own Exec lines.
  setup_root
  STUB_NFT_SERVICE=enabled setup lanblock
  check "lanblock refuses while Debian's nftables.service is enabled" 1 "flush ruleset"
  setup_root
  rm -f "$R/etc/systemd/system/nightshift-lanblock.service"
  setup lanblock
  check "lanblock refuses before nightshift-update has installed its unit" 1 "isn't installed"
  setup_root
  rm -rf "$R/var/lib/nightshift/metrics"
  setup lanblock
  check "lanblock refuses before tmpfiles has made the metrics folder" 1 "Run nightshift-setup tmpfiles first"
  setup_root
  printf 'table inet nightshift { chain broken {\n' >"$R/usr/local/lib/nightshift/setup/files/lanblock.nft"
  setup lanblock
  check "a lanblock.nft that nft refuses changes nothing" 1 "nft refused"
  if [ ! -e "$R/etc/nightshift/lanblock.nft" ] && ! nft list table inet nightshift >/dev/null 2>&1; then
    ok "... nothing written, nothing loaded"
  else not_ok "... nothing written, nothing loaded"; fi
  setup_root
  sed -i 's#^ExecStart=.*#ExecStart=/bin/true#' "$R/etc/systemd/system/nightshift-lanblock.service"
  setup lanblock
  check "lanblock checks the table really loaded, not just that its unit ran" 1 "the LAN block didn't load"
  not_said "... and doesn't report it loaded" "LAN block loaded"
  setup_root
  setup lanblock
  check "lanblock loads the table through its unit" 0 "LAN block loaded"
  nft list chain inet nightshift lan_block >"$W/chain" 2>&1
  # (nft lists the interface set sorted.)
  yes_if "... on the forward hook, before Docker's own rules, accepting anything it doesn't drop" \
    grep -qF 'type filter hook forward priority filter - 10; policy accept;' "$W/chain"
  for rule in 'iifname { "br-*", "docker0" } ip saddr != @docker4 counter packets 0 bytes 0 drop' \
    'iifname { "br-*", "docker0" } ct state invalid,untracked counter packets 0 bytes 0 drop' \
    'iifname { "br-*", "docker0" } ct direction original ct original ip daddr != @docker4 ct original ip daddr @private4 counter packets 0 bytes 0 drop' \
    'ip saddr @docker4 ct direction original ct original ip daddr != @docker4 ct original ip daddr @private4 counter packets 0 bytes 0 drop' \
    'meta nfproto ipv6 iifname { "br-*", "docker0" } counter packets 0 bytes 0 drop'; do
    if grep -qF -- "$rule" "$W/chain"; then ok "... with the rule: ${rule%% counter*} ... drop"
    else not_ok "... with the rule: ${rule%% counter*} ... drop"; fi
  done
  # Every address Docker hands out is in docker4, and the private ranges aren't.
  bip=$(jq -r '.bip' "$R/usr/local/lib/nightshift/setup/files/docker-daemon.json")
  pool=$(jq -r '.["default-address-pools"][0].base' "$R/usr/local/lib/nightshift/setup/files/docker-daemon.json")
  for addr in "${bip%/*}" "${pool%.0/*}.1" "${pool%%.*}.$(echo "$pool" | cut -d. -f2).255.254" \
    $(awk -F'\t' '!/^#/ { print $5 }' "$R/usr/local/lib/nightshift/setup/networks.tsv"); do
    yes_if "Docker's address $addr is in docker4" in_set docker4 "$addr"
  done
  yes_if "the household range's 10.199.0.1 is in docker4" in_set docker4 10.199.0.1
  for addr in 192.168.1.1 172.16.0.1 10.0.0.1 100.64.0.1 169.254.1.1; do
    yes_if "the private address $addr is in private4" in_set private4 "$addr"
    yes_if "... and not in docker4" bash -c "! nft get element inet nightshift docker4 '{ $addr }'"
  done
  printf '%s\n' '# /etc/systemd/system/docker.service.d/10-lanblock.conf (nightshift-setup lanblock)' \
    '# Docker refuses to start unless the LAN block is loaded.' '[Unit]' 'Wants=nightshift-lanblock.service' \
    'After=nightshift-lanblock.service' '[Service]' 'ExecStartPre=/usr/sbin/nft list chain inet nightshift lan_block' \
    >"$W/dropin-expected"
  yes_if "Docker won't start without the table (the drop-in, exactly)" cmp -s "$W/dropin-expected" "$R/etc/systemd/system/docker.service.d/10-lanblock.conf"
  called "... both units are enabled" "systemctl enable nightshift-lanblock.service nightshift-lanblock-metric.timer"
  file_has "... and the metric unit ran its script" /var/lib/nightshift/metrics/lanblock.prom "nightshift_lanblock_loaded 1"
  if [ "$(stat -c '%a' "$R/var/lib/nightshift/metrics/lanblock.prom")" = 644 ]; then ok "... leaving a file node_exporter can read (0644)"
  else not_ok "... leaving a file node_exporter can read (0644)"; fi
  # A changed lanblock.nft takes effect on the next run, through the unit's reload.
  sed -i 's#192.168.0.0/16 }#192.168.0.0/16, 198.18.0.0/15 }#' "$R/usr/local/lib/nightshift/setup/files/lanblock.nft"
  STUB_ACTIVE_EXIT=0 setup lanblock
  check "running it again reloads the table" 0
  called "... through the unit's reload, not a restart" "systemctl reload nightshift-lanblock.service"
  yes_if "... and the reload loads the changed file" in_set private4 198.18.0.1
  if [ "$(nft list chain inet nightshift lan_block | grep -c ' drop$')" = 5 ]; then ok "... leaving one copy of each rule"
  else not_ok "... leaving one copy of each rule"; fi
  nft delete table inet nightshift
  NS_ROOT=$R bash "$R/usr/local/lib/nightshift/maintenance/lanblock-metric.sh" >"$W/out" 2>&1
  file_has "the metric reports 0 once the table is gone" /var/lib/nightshift/metrics/lanblock.prom "nightshift_lanblock_loaded 0"

  # docker
  setup_root
  mkdir -p "$R/etc/systemd/system/docker.service.d"
  cp "$R/usr/local/lib/nightshift/setup/files/docker-lanblock.conf" "$R/etc/systemd/system/docker.service.d/10-lanblock.conf"
  setup docker
  check "docker refuses while the LAN block isn't loaded, even with its drop-in in place" 1 "LAN block isn't loaded"
  not_called "... before installing anything" "apt-get install"
  setup_root
  nft -f "$R/usr/local/lib/nightshift/setup/files/lanblock.nft"
  setup docker
  check "docker refuses without the drop-in, even with the LAN block loaded" 1 "drop-in is missing"
  not_called "... before installing anything" "apt-get install"
  setup_root
  setup lanblock >/dev/null 2>&1
  : >"$CALLS"
  STUB_KEY=$W/docker.asc setup docker
  check "docker installs once the LAN block is loaded and Docker's key matches" 0
  called "... Docker's packages" "apt-get install -y -q --no-install-recommends -o DPkg::Lock::Timeout=300 docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
  if [ "$(grep -c '^apt-get update' "$CALLS")" = 2 ]; then ok "... after reading Docker's repository (a second apt-get update)"
  else not_ok "... after reading Docker's repository (a second apt-get update)"; fi
  file_has "... with the majors pinned" /etc/apt/preferences.d/docker "Pin: version 5:29.*"
  file_has "... live-restore on" /etc/docker/daemon.json '"live-restore": true'
  if jq -e '.bip == "10.200.0.1/24" and .["default-address-pools"][0].base == "10.201.0.0/16" and .ip == "127.0.0.1"' \
    "$R/etc/docker/daemon.json" >/dev/null; then
    ok "... and daemon.json is valid JSON with the design's addresses, publishing on 127.0.0.1 by default"
  else not_ok "... and daemon.json is valid JSON with the design's addresses, publishing on 127.0.0.1 by default"; fi
  called_like "... Docker's key comes from Docker's own address" "curl -fsSL --proto =https --tlsv1.2 https://download.docker.com/linux/debian/gpg"
  if [ "$(GNUPGHOME=$(mktemp -d) gpg --batch --show-keys --with-colons "$R/etc/apt/keyrings/docker.asc" 2>/dev/null |
    awk -F: '$1 == "fpr" { print $10; exit }')" = 9DC858229FC7DD38854AE2D88D81803C0EBFCD88 ]; then
    ok "... the keyring apt uses holds the pinned key"
  else not_ok "... the keyring apt uses holds the pinned key"; fi
  if grep -qxF 'Signed-By: /etc/apt/keyrings/docker.asc' "$R/etc/apt/sources.list.d/docker.sources" &&
    grep -qxF 'URIs: https://download.docker.com/linux/debian' "$R/etc/apt/sources.list.d/docker.sources"; then
    ok "... and Docker's source is signed by exactly that keyring"
  else not_ok "... and Docker's source is signed by exactly that keyring"; fi
  setup_root
  setup lanblock >/dev/null 2>&1
  : >"$CALLS"
  STUB_KEY=$W/other.asc setup docker
  check "a Docker signing key with another fingerprint is refused" 1 "not the pinned"
  not_called "... before installing anything" "docker-ce"
  yes_if "... and isn't trusted" test ! -e "$R/etc/apt/keyrings/docker.asc"
  cat "$W/docker.asc" "$W/other.asc" >"$W/two.asc"
  STUB_KEY=$W/two.asc setup docker
  check "a key file with a second key in it is refused" 1 "isn't one key"
  STUB_KEY=$W/docker.asc STUB_LIVE_RESTORE=false setup docker
  check "Docker running without live-restore is reported" 1 "without live-restore"

  # lanblock-test: every target must report back, in order, and time out; the
  # internet must answer.
  setup_root
  all='192.0.2.1 53|192.0.2.1 80|192.168.100.1 80|192.0.2.50 22|192.0.2.50 53|192.0.2.50 445'
  probe_file() { # probe_file <name> <rc for each target> [internet rc|none]
    : >"$W/$1"
    local t IFS='|'
    for t in $all; do echo "$t $2" >>"$W/$1"; done
    [ "${3-0}" = none ] || echo "internet ${3-0}" >>"$W/$1"
  }
  probe_file probe-ok 124
  : >"$CALLS"
  STUB_PROBE_FILE=$W/probe-ok setup lanblock-test
  check "lanblock-test passes when every LAN target times out and the internet answers" 0 "LAN block test passed"
  called_like "... probing from the default bridge" "docker run --rm --network bridge"
  called_like "... at each LAN target" "192.0.2.1 53 192.0.2.1 80 192.168.100.1 80 192.0.2.50 22 192.0.2.50 53 192.0.2.50 445"
  : >"$CALLS"
  STUB_PROBE_FILE=$W/probe-ok STUB_NETWORKS="admin obs egress_oncall" setup lanblock-test
  called_like "... and from each non-internal network that exists" "docker run --rm --network admin"
  called_like "... (egress_oncall too)" "docker run --rm --network egress_oncall"
  not_called "... but not from an internal one" "--network obs"
  probe_file probe-reached 124
  sed -i 's/^192.0.2.50 22 124$/192.0.2.50 22 1/' "$W/probe-reached"
  STUB_PROBE_FILE=$W/probe-reached setup lanblock-test
  check "it fails when a LAN target answers, even with a refusal" 1 "192.0.2.50:22 answered"
  probe_file probe-offline 124 1
  STUB_PROBE_FILE=$W/probe-offline setup lanblock-test
  check "it fails when the internet is unreachable too" 1 "proves nothing"
  : >"$W/probe-empty"
  STUB_PROBE_FILE=$W/probe-empty setup lanblock-test
  check "it fails when the probe reports nothing" 1 "reported 0 of 6 targets"
  echo "internet 0" >"$W/probe-only-internet"
  STUB_PROBE_FILE=$W/probe-only-internet setup lanblock-test
  check "it fails when the probe reports only the internet" 1 "reported 0 of 6 targets"
  probe_file probe-no-internet 124 none
  STUB_PROBE_FILE=$W/probe-no-internet setup lanblock-test
  check "it fails when the probe never checks the internet" 1 "no internet check"
  probe_file probe-swapped 124
  sed -i '1{h;d};2{G}' "$W/probe-swapped"
  STUB_PROBE_FILE=$W/probe-swapped setup lanblock-test
  check "it fails when the results come back out of order" 1 "unexpected probe output"
  { echo "internet 0"; probe_file probe-tmp 124 none; cat "$W/probe-tmp"; } >"$W/probe-internet-first"
  STUB_PROBE_FILE=$W/probe-internet-first setup lanblock-test
  check "it fails when the internet line comes before the targets" 1 "unexpected probe output"

  # An extra LAN host from lan.conf is probed too.
  setup_root
  printf 'LAN_CIDR=192.0.2.0/24\nLAN_TEST_HOST=192.0.2.60\n' >"$R/etc/nightshift/lan.conf"
  all='192.0.2.1 53|192.0.2.1 80|192.168.100.1 80|192.0.2.50 22|192.0.2.50 53|192.0.2.50 445|192.0.2.60 22|192.0.2.60 445'
  probe_file probe-extra 124
  : >"$CALLS"
  STUB_PROBE_FILE=$W/probe-extra setup lanblock-test
  check "lanblock-test probes LAN_TEST_HOST as well" 0 "192.0.2.60:445 is blocked"
  called_like "... asking the container for it" "192.0.2.60 22 192.0.2.60 445"

  # networks: creates each network the stacks use from its networks.tsv row, and
  # refuses one that exists with other settings.
  setup_root
  setup networks
  check "networks creates the monitoring stack's networks" 0
  create='docker network create --driver bridge --label io.nightshift.managed=true --subnet'
  mode='-o com.docker.network.bridge.gateway_mode_ipv4'
  called "... probe is internal, with an address on the host" "$create 10.200.1.0/24 --gateway 10.200.1.1 $mode=nat --internal probe"
  called "... obs is internal, with none" "$create 10.200.2.0/24 --gateway 10.200.2.1 $mode=isolated --internal obs"
  called "... admin isn't internal" "$create 10.200.7.0/24 --gateway 10.200.7.1 $mode=nat admin"
  called "... and neither is egress_alertmanager" "$create 10.200.12.0/24 --gateway 10.200.12.1 $mode=nat egress_alertmanager"
  yes_if "... and no others" test "$(grep -c '^docker network create' "$CALLS")" = 4
  STUB_DOCKER_EXIT=1 setup networks
  check "networks fails when Docker won't create one" 1 "can't create the network probe"

  mkdir -p "$W/nets"
  nets_ok() {
    echo 'probe|bridge|true|false|10.200.1.0/24|10.200.1.1|nat|true|' >"$W/nets/probe"
    echo 'obs|bridge|true|false|10.200.2.0/24|10.200.2.1|isolated|true|' >"$W/nets/obs"
    echo 'admin|bridge|false|false|10.200.7.0/24|10.200.7.1|nat|true|' >"$W/nets/admin"
    echo 'egress_alertmanager|bridge|false|false|10.200.12.0/24|10.200.12.1|nat|true|' >"$W/nets/egress_alertmanager"
  }
  nets_ok
  : >"$CALLS"
  STUB_NETWORKS="probe obs admin egress_alertmanager" STUB_NET_DIR=$W/nets setup networks
  check "networks again changes nothing when they all match" 0 "already there"
  not_called "... no create" "docker network create"
  called "... after reading each one's real settings" 'docker network inspect obs --format {{.Name}}|{{.Driver}}|{{.Internal}}|{{.EnableIPv6}}|{{range .IPAM.Config}}{{.Subnet}}|{{.Gateway}}|{{end}}{{index .Options "com.docker.network.bridge.gateway_mode_ipv4"}}|{{index .Labels "io.nightshift.managed"}}|{{index .Options "com.docker.network.bridge.name"}}'
  for bad in 'obs|bridge|false|false|10.200.2.0/24|10.200.2.1|isolated|true|' 'obs|bridge|true|true|10.200.2.0/24|10.200.2.1|isolated|true|' \
    'obs|bridge|true|false|10.200.2.0/24|10.200.2.1|nat|true|' 'obs|bridge|true|false|10.201.0.0/24|10.201.0.1|isolated|true|' \
    'obs|bridge|true|false|10.200.2.0/24|10.200.2.1|isolated||' 'obs|macvlan|true|false|10.200.2.0/24|10.200.2.1|isolated|true|' \
    'obs|bridge|true|false|10.200.2.0/24|10.200.2.1|isolated|true|lan0'; do
    nets_ok
    echo "$bad" >"$W/nets/obs"
    STUB_NETWORKS="probe obs admin egress_alertmanager" STUB_NET_DIR=$W/nets setup networks
    check "an existing network with other settings is refused ($bad)" 1 "obs exists with other settings"
  done
  tsv=$R/usr/local/lib/nightshift/setup/networks.tsv
  cp "$tsv" "$W/networks.good"
  # One bad field at a time, in obs's row.
  for edit in 's/10.200.2.0\/24/10.200.2.1\/24/' 's/10.200.2.0\/24/--help/' 's/\t10.200.2.1\t/\t10.200.3.1\t/' 's/^obs\tcontrol\tyes/obs\tcontrol\tmaybe/' \
    's/^obs\tcontrol/obs\tother/' '/^obs/s/isolated/routed/' 's/^obs\tcontrol\tyes/obs\tcontrol\tno/' '/^obs\t/d' '/^obs\t/p'; do
    sed "$edit" "$W/networks.good" >"$tsv"
    : >"$CALLS"
    setup networks
    check "a bad obs row in networks.tsv is refused ($edit)" 1 "networks.tsv"
    not_called "... and obs isn't created" " obs"
  done

  # On a nat row nothing else would catch it, and the network would not be internal.
  sed 's/^probe\tapp\tyes/probe\tapp\tYes/' "$W/networks.good" >"$tsv"
  : >"$CALLS"
  setup networks
  check "an \"internal\" that isn't yes or no is refused" 1 "bad row for probe"
  not_called "... and nothing is created" "docker network create"

  # node-exporter: only behind ufw, with the textfile folder, and checked after.
  ufw_node="ufw allow from 10.200.1.10 to 10.200.1.1 port 9100 proto tcp comment 'nightshift: node_exporter for Prometheus'"
  echo "$ufw_node" >"$W/ufw-node"
  printf '%s\n' 'node_textfile_scrape_error 0' 'nightshift_lanblock_loaded 1' 'node_power_supply_online{power_supply="AC"} 1' >"$W/node-ok"
  setup_root
  STUB_UFW_ADDED=$W/ufw-node STUB_NODE_METRICS=$W/node-ok setup node-exporter
  check "node-exporter installs behind ufw" 0
  called "... Debian's package, without the extra collectors" "apt-get install -y -q --no-install-recommends -o DPkg::Lock::Timeout=300 curl prometheus-node-exporter"
  called "... restarted with our options" "systemctl restart prometheus-node-exporter.service"
  called "... at every boot" "systemctl enable prometheus-node-exporter.service"
  printf '%s\n' '[Service]' 'ExecStart=' \
    'ExecStart=/usr/bin/prometheus-node-exporter --collector.textfile.directory=/var/lib/nightshift/metrics' >"$W/node-unit"
  yes_if "... which clear Debian's ExecStart, then read the metrics folder" diff "$W/node-unit" \
    <(grep -v '^#' "$R/etc/systemd/system/prometheus-node-exporter.service.d/10-nightshift.conf")
  called "... and are in place before the package first starts it" "options in place at install"
  yes_if "... (systemd reloaded before it too)" test \
    "$(grep -n 'daemon-reload' "$CALLS" | head -1 | cut -d: -f1)" -lt "$(grep -n 'install.*prometheus-node-exporter' "$CALLS" | cut -d: -f1)"
  for wait in 0 '1;id' 'a[0]' 100; do
    STUB_UFW_ADDED=$W/ufw-node STUB_NODE_METRICS=$W/node-ok NS_WAIT=$wait setup node-exporter
    check "an NS_WAIT of \"$wait\" is refused" 1 "NS_WAIT must be"
  done
  mv "$R/var/lib/nightshift/metrics" "$R/var/lib/nightshift/metrics.off"
  : >"$CALLS"
  STUB_UFW_ADDED=$W/ufw-node STUB_NODE_METRICS=$W/node-ok setup node-exporter
  check "node-exporter refuses without the metrics folder" 1 "Run nightshift-setup tmpfiles first"
  not_called "... before installing anything" "apt-get install"
  mv "$R/var/lib/nightshift/metrics.off" "$R/var/lib/nightshift/metrics"
  : >"$CALLS"
  STUB_UFW_DEFAULT=allow STUB_UFW_ADDED=$W/ufw-node STUB_NODE_METRICS=$W/node-ok setup node-exporter
  check "node-exporter refuses when ufw lets connections in by default" 1 "lets connections in by default"
  not_called "... before installing anything" "apt-get install"
  sed 's/from 10.200.1.10/from any/' "$W/ufw-node" >"$W/ufw-any"
  : >"$CALLS"
  STUB_UFW_ADDED=$W/ufw-any STUB_NODE_METRICS=$W/node-ok setup node-exporter
  check "... or when its rule is for another address" 1 "Run nightshift-setup ufw first"
  not_called "... before installing anything" "apt-get install"
  : >"$CALLS"
  STUB_UFW_STATUS=inactive STUB_UFW_ADDED=$W/ufw-node STUB_NODE_METRICS=$W/node-ok setup node-exporter
  check "node-exporter refuses while ufw is off" 1 "ufw isn't on"
  not_called "... before installing anything" "apt-get install"
  : >"$CALLS"
  STUB_NODE_METRICS=$W/node-ok setup node-exporter
  check "node-exporter refuses without its ufw rule" 1 "Run nightshift-setup ufw first"
  not_called "... before installing anything" "apt-get install"
  grep -v lanblock "$W/node-ok" >"$W/node-nofile"
  STUB_UFW_ADDED=$W/ufw-node STUB_NODE_METRICS=$W/node-nofile NS_WAIT=1 setup node-exporter
  check "node-exporter fails when the metrics folder isn't read" 1 "doesn't show Nightshift's own metrics"
  sed 's/error 0/error 1/' "$W/node-ok" >"$W/node-error"
  STUB_UFW_ADDED=$W/ufw-node STUB_NODE_METRICS=$W/node-error NS_WAIT=1 setup node-exporter
  check "... or when a file in it can't be read" 1 "can't read a file"
  grep -v power_supply "$W/node-ok" >"$W/node-noac"
  STUB_UFW_ADDED=$W/ufw-node STUB_NODE_METRICS=$W/node-noac setup node-exporter
  check "a server with no AC reading is told that OnBattery can't fire" 0 "OnBattery can't fire"

  # secrets: asks for the webhook, makes up the passwords, and never shows either.
  setup_root
  hook="https://discord.com/api/webhooks/123456789012345678/$(printf 'aB3_%.0s' {1..17})"
  S=$R/etc/nightshift/secrets
  mkdir -p "$W/spy"
  for cmd in mkpasswd chown chmod mv cat install rm tr od head; do
    printf '#!/bin/bash\nprintf "%%s\\n" "%s $*" >>"%s"\nexec %s "$@"\n' "$cmd" "$W/args" "$(command -v "$cmd")" >"$W/spy/$cmd"
    chmod +x "$W/spy/$cmd"
  done
  secrets() { printf '%s\n' "$1" | env NS_ROOT="$R" PATH="${BROKEN:+$BROKEN:}$W/spy:$STUB:$PATH" timeout 60 bash "$src/host/setup/nightshift-setup" secrets >"$W/out" 2>&1; rc=$?; }
  for bad in 'https://example.com/api/webhooks/123456789012345678/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' \
    "${hook/https/http}" "$hook/slack" "x$hook" "${hook/discord.com/discord.com.example.com}" "${hook:0:60}" "$hook ${hook}" ''; do
    secrets "$bad"
    check "secrets refuses what isn't a Discord webhook (${bad:0:44}...)" 1 "isn't a Discord webhook"
    yes_if "... and writes no webhook" test ! -e "$S/alertmanager/discord_webhook"
    [ -z "$bad" ] || not_said "... and doesn't show it" "${bad:(-20)}"
  done
  setup_root
  : >"$W/args"
  secrets "$hook"
  check "secrets writes every file" 0
  called "... after installing mkpasswd's package" "apt-get install -y -q --no-install-recommends -o DPkg::Lock::Timeout=300 whois"
  cp "$W/args" "$W/args-first"
  yes_if "... recording every program it runs" grep -qx 'mkpasswd --method=bcrypt --rounds=10 --stdin' "$W/args-first"
  for f in alertmanager/discord_webhook grafana/admin_password prometheus/password prometheus/alertmanager_password; do
    if grep -qF -- "$(cat "$S/$f")" "$W/args-first" "$CALLS"; then not_ok "... and $f is never one's argument"; else ok "... and $f is never one's argument"; fi
  done
  said "... and how to give Grafana a new password" "reset-admin-password --password-from-stdin"
  not_said "... never showing the webhook" "aB3_aB3_"
  yes_if "... the webhook exactly" test "$(cat "$S/alertmanager/discord_webhook")" = "$hook"
  (cd "$S" && find . -mindepth 1 -printf '%y %m %U:%G %P\n' | sort -k4) >"$W/secret-files"
  printf '%s\n' 'd 750 0:0 alertmanager' 'f 400 65534:65534 alertmanager/discord_webhook' \
    'f 400 65534:65534 alertmanager/password' 'f 400 65534:65534 alertmanager/web.yml' 'd 750 0:0 grafana' 'f 400 472:0 grafana/admin_password' 'f 400 472:0 grafana/prometheus_password' \
    'd 750 0:0 prometheus' 'f 400 65534:65534 prometheus/alertmanager_password' \
    'f 400 65534:65534 prometheus/password' 'f 400 65534:65534 prometheus/web.yml' >"$W/secret-want"
  yes_if "... each readable only by the service that uses it" diff "$W/secret-want" "$W/secret-files"
  yes_if "... in a folder only root can open" test "$(stat -c '%a %u:%g' "$S")" = "750 0:0"
  for f in grafana/admin_password prometheus/password prometheus/alertmanager_password; do
    yes_if "... $f is 48 random hex digits" grep -qxE '[0-9a-f]{48}' "$S/$f"
    not_said "... and isn't shown" "$(cat "$S/$f")"
  done
  yes_if "... the three passwords differ" test "$(sort -u "$S/grafana/admin_password" "$S/prometheus/password" "$S/prometheus/alertmanager_password" | grep -c .)" = 3
  # match <label>: every copy of a password and every hash belong together.
  match() {
    local label=$1 pair web hash good=yes
    cmp -s "$S/prometheus/password" "$S/grafana/prometheus_password" || good=no
    cmp -s "$S/alertmanager/password" "$S/prometheus/alertmanager_password" || good=no
    for pair in prometheus alertmanager; do
      web=$S/$pair/web.yml
      hash=$(sed -n 's/^  nightshift: "\(.*\)"$/\1/p' "$web")
      [ "${#hash}" = 60 ] && [ "$(mkpasswd --method=bcrypt --salt="${hash:0:29}" --stdin <"$S/$pair/password")" = "$hash" ] || good=no
    done
    if [ "$good" = yes ]; then ok "$label"; else not_ok "$label"; fi
  }
  match "... with every copy and bcrypt hash matching its password"
  cp -r "$S" "$W/secrets-before"
  : >"$CALLS"
  secrets ''
  check "secrets again keeps every value and asks for nothing" 0 "kept"
  yes_if "... unchanged" diff -r "$W/secrets-before" "$S"
  # Any file of a set missing or empty: the whole set is made again, and the other isn't.
  for f in prometheus/password prometheus/web.yml grafana/prometheus_password alertmanager/password alertmanager/web.yml prometheus/alertmanager_password; do
    cp "$S/prometheus/password" "$W/old-prom"
    cp "$S/alertmanager/password" "$W/old-am"
    : >"$S/$f"
    secrets ''
    check "an empty $f has its whole set made again" 0
    match "... and everything matches"
    case $f in
      alertmanager/* | prometheus/alertmanager_password)
        no_if "... Alertmanager's password is new" cmp -s "$S/alertmanager/password" "$W/old-am"
        yes_if "... Prometheus's isn't touched" cmp "$S/prometheus/password" "$W/old-prom" ;;
      *)
        no_if "... Prometheus's password is new" cmp -s "$S/prometheus/password" "$W/old-prom"
        yes_if "... Alertmanager's isn't touched" cmp "$S/alertmanager/password" "$W/old-am" ;;
    esac
  done
  # Cut short right after the first file of the set is back: the next run must notice.
  mkdir -p "$W/broken"
  printf '#!/bin/bash\n%s "$@" || exit 1\ncase "$*" in *prometheus/password) kill -KILL $PPID ;; esac\n' "$(command -v mv)" >"$W/broken/mv"
  chmod +x "$W/broken/mv"
  unlink "$S/prometheus/password"
  BROKEN=$W/broken secrets ''
  check "a run that is cut short fails" 1
  yes_if "... with the first file already back" test -s "$S/prometheus/password"
  secrets ''
  check "... and the next run" 0
  match "... makes everything match again"
  # Its tools misbehave: nothing is saved, and the old set stays.
  cp "$S/prometheus/password" "$W/old-prom"
  unlink "$S/grafana/prometheus_password"
  unlink "$W/broken/mv"
  printf '#!/bin/bash\necho "\$6\$salt\$notbcrypt"\n' >"$W/broken/mkpasswd"
  chmod +x "$W/broken/mkpasswd"
  BROKEN=$W/broken secrets ''
  check "a hash that isn't bcrypt is refused" 1 "didn't give a bcrypt hash"
  unlink "$W/broken/mkpasswd"
  printf '#!/bin/bash\nexit 0\n' >"$W/broken/od"
  chmod +x "$W/broken/od"
  BROKEN=$W/broken secrets ''
  check "a password that isn't random hex is refused" 1 "can't make a random password"
  unlink "$W/broken/od"
  yes_if "... and the old password is still there both times" cmp "$S/prometheus/password" "$W/old-prom"
  printf '#!/bin/bash\n[ $# = 0 ] || exec %s "$@"\nexit 0\n' "$(command -v cat)" >"$W/broken/cat"
  chmod +x "$W/broken/cat"
  BROKEN=$W/broken secrets ''
  check "an empty value is never saved" 1 "nothing to write"
  unlink "$W/broken/cat"
  secrets ''
  check "... and the next run" 0
  match "... makes everything match"
  unlink "$S/grafana/admin_password"
  secrets ''
  check "Grafana's own password is made again alone" 0 "reset-admin-password"
  not_said "... with nothing else to recreate" "force-recreate"
  unlink "$S/prometheus/web.yml"
  secrets ''
  said "... saying what to recreate" "docker compose"
  yes_if "... leaving no temporary files" test -z "$(find "$S" -name '*.new*')"
  env NS_ROOT="$R" setpriv --reuid=nobody --regid=nogroup --clear-groups bash "$src/host/setup/secrets-init.sh" >"$W/out" 2>&1
  rc=$?
  check "secrets-init.sh refuses to run without root" 1 "run it as root"
  # On a real terminal, what is pasted at the prompt never shows.
  setup_root
  : >"$W/tty"
  (
    for _ in $(seq 100); do grep -q 'nothing shows as you paste' "$W/tty" && break; sleep 0.1; done
    sleep 0.3
    printf '%s\n' "$hook"
    sleep 2
  ) | env NS_ROOT="$R" PATH="$W/spy:$STUB:$PATH" timeout 60 script -qefc "bash $src/host/setup/nightshift-setup secrets" /dev/null >"$W/tty" 2>&1
  yes_if "at a terminal, the webhook is saved" test "$(cat "$S/alertmanager/discord_webhook")" = "$hook"
  if grep -q 'made alertmanager/discord_webhook' "$W/tty" && ! grep -qF 'aB3_aB3_' "$W/tty"; then ok "... and never shown"; else not_ok "... and never shown"; fi
  rm -rf "$W/secrets-before"

  # "all" runs every step, in the runbook's order.
  setup_root
  mkdir -p "$R/home/nsadmin/.ssh" && cat "$W/key.pub" >"$R/home/nsadmin/.ssh/authorized_keys"
  all='192.0.2.1 53|192.0.2.1 80|192.168.100.1 80|192.0.2.50 22|192.0.2.50 53|192.0.2.50 445'
  STUB_KEY=$W/docker.asc STUB_PROBE_FILE=$W/probe-ok STUB_SS_FILE=$W/ss-lan STUB_UFW_ADDED=$W/ufw-node \
    STUB_NODE_METRICS=$W/node-ok setup all
  check "all runs every step" 0 "LAN block test passed"
  grep '^== ' "$W/out" | tr '\n' ' ' >"$W/order"
  yes_if "... in the runbook's order" test "$(cat "$W/order")" = \
    "== tmpfiles == basics == ssh == ufw == upgrades == tlp == watchdog == lanblock == docker == networks == node-exporter == lanblock-test "
  nft delete table inet nightshift 2>/dev/null

  # write_metric takes a plain writer name only.
  mkdir -p "$W/m/var/lib/nightshift/metrics"
  (export NS_ROOT=$W/m; . "$src/host/lib/metrics.sh"; echo x | write_metric '../escape') >"$W/out" 2>&1
  rc=$?
  check "write_metric refuses a writer name with a path in it" 1 "bad writer name"
  yes_if "... and writes nothing outside the metrics folder" test ! -e "$W/m/var/lib/nightshift/escape.prom"

  # The probe script itself, run for real in this container: the router plays a
  # local address that refuses at once, and the LAN addresses are dropped by an
  # nft rule, so they time out.
  # The drop rule must be in place first, or the probe would really try to reach
  # 192.168.100.1 from this machine.
  if ! nft -f - <<'EOF' || ! nft list chain inet probetest out | tr -s ' \n\t' ' ' | grep -q '192.168.0.0/16 } drop'; then
table inet probetest {
  chain out { type filter hook output priority 0; policy accept; ip daddr { 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 192.0.2.0/24 } drop; }
}
EOF
    echo "setup failed: the probe test's drop rule didn't load" >&2
    exit 1
  fi
  STUB_ROUTER=127.0.0.1 setup lanblock-test
  check "the real probe reports a refusing address as answered" 1 "127.0.0.1:53 answered"
  said "... and a dropped one as blocked" "192.0.2.50:22 is blocked"
  not_said "... and reaches the internet" "proves nothing"
  not_said "... after checking it" "no internet check"
  nft delete table inet probetest
fi

echo
echo "$passed passed, $failed failed"
[ $((passed + failed)) -gt 0 ] || { echo "no tests ran: check the section names" >&2; exit 1; }
[ "$failed" -eq 0 ]
