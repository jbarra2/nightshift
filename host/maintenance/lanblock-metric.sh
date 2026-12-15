#!/bin/bash
# Writes nightshift_lanblock_loaded: 1 when the LAN block's chain is loaded, 0 when
# it isn't (docs/design/network.md). Run every 5 minutes by
# nightshift-lanblock-metric.timer; LanBlockMissing alerts on 0 or a missing value.
set -euo pipefail
. "${NS_ROOT-}/usr/local/lib/nightshift/lib/metrics.sh"
if nft list chain inet nightshift lan_block >/dev/null 2>&1; then
  loaded=1
else
  loaded=0
fi
printf '%s\n' \
  '# HELP nightshift_lanblock_loaded 1 when the nftables LAN block for containers is loaded.' \
  '# TYPE nightshift_lanblock_loaded gauge' \
  "nightshift_lanblock_loaded $loaded" | write_metric lanblock
