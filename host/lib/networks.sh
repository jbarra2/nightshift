# shellcheck shell=bash
# networks_ensure <networks.tsv> <name>...: creates each named Docker network that
# isn't there yet, from its row (docs/design/network.md). A network that exists with
# other settings is refused, never changed: one that had lost its "internal" setting
# would quietly give its containers a way out. Needs host/lib/conf.sh.

net_die() {
  echo "${0##*/}: $*" >&2
  exit 1
}

networks_ensure() {
  local tsv=$1 name class internal subnet gateway mode want have flag
  local key=com.docker.network.bridge.gateway_mode_ipv4
  shift
  for name in "$@"; do
    [ "$(awk -F'\t' -v n="$name" '$1 == n' "$tsv" | wc -l)" = 1 ] ||
      net_die "networks.tsv needs exactly one row for $name."
    IFS=$'\t' read -r _ class internal subnet gateway mode _ < <(awk -F'\t' -v n="$name" '$1 == n' "$tsv")
    [[ $name =~ ^[a-z][a-z0-9_]{0,40}$ && $class =~ ^(app|control|egress|household)$ &&
      $internal =~ ^(yes|no)$ && $mode =~ ^(nat|isolated)$ ]] &&
      cidr4_check "$subnet" && ipv4_in_cidr "$gateway" "$subnet" ||
      net_die "networks.tsv has a bad row for $name."
    # Isolated means no address on the host, so only an internal network can be.
    [ "$mode" = nat ] || [ "$internal" = yes ] || net_die "networks.tsv: $name is isolated but not internal."
    flag=() want=false
    if [ "$internal" = yes ]; then flag=(--internal) want=true; fi
    # The last field stays empty: Docker names the bridge, as the LAN block expects.
    want="$name|bridge|$want|false|$subnet|$gateway|$mode|true|"
    if have=$(docker network inspect "$name" --format "{{.Name}}|{{.Driver}}|{{.Internal}}|{{.EnableIPv6}}|{{range .IPAM.Config}}{{.Subnet}}|{{.Gateway}}|{{end}}{{index .Options \"$key\"}}|{{index .Labels \"io.nightshift.managed\"}}|{{index .Options \"com.docker.network.bridge.name\"}}" 2>/dev/null); then
      [ "$have" = "$want" ] ||
        net_die "the network $name exists with other settings. Expected $want, found $have. Stop what uses it, remove it (sudo docker network rm $name), and run this again."
      echo "  ok   $name ($subnet) is already there"
      continue
    fi
    docker network create --driver bridge --label io.nightshift.managed=true --subnet "$subnet" \
      --gateway "$gateway" -o "$key=$mode" "${flag[@]}" "$name" >/dev/null ||
      net_die "can't create the network $name."
    echo "  ok   $name ($subnet) created"
  done
}
