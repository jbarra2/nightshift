#!/bin/sh
# Rehearses the monitoring stack in a throwaway stand-in for the server (needs
# Docker), from the repo root:  sh stacks/monitoring/test/in-docker.sh [static|live]...
#
# The stand-in is a privileged Debian 13 container with its own Docker, ufw, LAN
# block and node_exporter. It mounts host/ and stacks/ read-only, and everything in
# it goes when it ends. "live" pulls the stack's images and takes a few minutes.
set -eu
image=debian@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2
top=$(git rev-parse --show-toplevel)
mount=$(cygpath -m "$top" 2>/dev/null || printf '%s' "$top")
MSYS_NO_PATHCONV=1 exec docker run --rm --privileged --cgroupns=private --hostname stand-in -e NS_STACK_TEST=container \
  -v /var/lib/docker -v "$mount/host:/opt/nightshift/host:ro" -v "$mount/stacks:/opt/nightshift/stacks:ro" \
  "$image" bash /opt/nightshift/stacks/monitoring/test/run.sh "$@"
