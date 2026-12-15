# shellcheck shell=bash
# write_metric <writer>: writes stdin to <metrics dir>/<writer>.prom for
# node_exporter's textfile collector (docs/design/host-ops.md, "Shared plumbing").
# It writes a temp file in the same directory and renames it, so node_exporter
# never reads half a file. NS_ROOT prefixes the path in tests.

write_metric() {
  local writer=$1 dir="${NS_ROOT-}/var/lib/nightshift/metrics" tmp
  [[ $writer =~ ^[a-z0-9][a-z0-9-]{0,40}$ ]] || {
    echo "write_metric: bad writer name" >&2
    return 1
  }
  [ -d "$dir" ] || {
    echo "write_metric: $dir is missing (run: nightshift-setup tmpfiles)" >&2
    return 1
  }
  tmp=$(mktemp "$dir/.$writer.prom.XXXXXX") || return 1
  if ! cat >"$tmp" || ! chmod 0644 "$tmp" || ! mv -f "$tmp" "$dir/$writer.prom"; then
    rm -f "$tmp"
    return 1
  fi
}
