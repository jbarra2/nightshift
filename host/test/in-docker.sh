#!/bin/sh
# Runs host/test/run.sh in a throwaway Debian 13 container (needs Docker), from
# the repo root:  sh host/test/in-docker.sh [conf|update|setup]...
#
# First, here: every script under host/ that git tracks must be tracked as
# executable, because nightshift-update installs each file with the mode git
# records. Then only host/ is mounted, read-only. NET_ADMIN lets nft load tables
# inside the container's own network namespace; nothing outside the container is
# touched.
set -eu
image=debian@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2
top=$(git rev-parse --show-toplevel)

bad=$(git -C "$top" ls-files -s -- host | while read -r mode _ _ path; do
  if head -c 2 "$top/$path" | grep -q '#!' && [ "$mode" != 100755 ]; then echo "$path"; fi
done)
if [ -n "$bad" ]; then
  echo "in-docker.sh: these scripts are tracked without the executable bit (git update-index --chmod=+x):" >&2
  echo "$bad" | sed 's/^/  /' >&2
  exit 1
fi
untracked=$(git -C "$top" ls-files --others --exclude-standard -- host)
if [ -n "$untracked" ]; then
  echo "in-docker.sh: note: some files under host/ aren't tracked yet, so their modes weren't checked." >&2
fi

mount=$(cygpath -m "$top/host" 2>/dev/null || printf '%s' "$top/host")
MSYS_NO_PATHCONV=1 exec docker run --rm --cap-add NET_ADMIN -e NS_HOST_TEST=container \
  -v "$mount:/src/host:ro" "$image" bash -c '
  set -e
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq >/dev/null
  apt-get install -y -qq --no-install-recommends git openssh-client util-linux nftables \
    iproute2 gnupg ca-certificates curl jq whois >/dev/null
  exec bash /src/host/test/run.sh "$@"
' _ "$@"
