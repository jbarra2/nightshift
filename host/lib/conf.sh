# shellcheck shell=bash
# Validated config parsing for host scripts (docs/design/host-ops.md).
#
# A config file under /etc/nightshift/ holds KEY=value lines, blank lines and
# "# comment" lines. It is read, never sourced, so a value can't run code.
#
#   conf_load <file> NAME=REGEX ... [?NAME=REGEX ...]
#
# Each NAME=REGEX names an allowed key and the pattern its whole value must
# match. A leading ? makes the key optional: left out or left empty, it is set
# to ''. The file
# must be owned by root and not writable by group or others. Unknown keys,
# repeated keys, missing keys, malformed lines and values that don't match are
# all refused. On success each key is set as a shell variable of the same name.

conf_die() {
  echo "${0##*/}: $*" >&2
  exit 1
}

conf_load() {
  local file=$1 spec name re optional line key value n=0
  shift
  local -A pattern=() required=() seen=()
  for spec in "$@"; do
    optional=no
    if [[ $spec == \?* ]]; then optional=yes spec=${spec#\?}; fi
    name=${spec%%=*}
    re=${spec#*=}
    [[ $name =~ ^[A-Z][A-Z0-9_]*$ && $spec == *=* ]] || conf_die "bad config spec: $spec"
    pattern[$name]=$re
    [ "$optional" = yes ] || required[$name]=1
  done
  [ -f "$file" ] || conf_die "$file is missing. Copy its .example from the repo and fill it in."
  conf_check_owner "$file"
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=${line%$'\r'}
    [[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
    [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || conf_die "$file line $n is not KEY=value."
    key=${BASH_REMATCH[1]}
    value=${BASH_REMATCH[2]}
    [ -n "${pattern[$key]+x}" ] || conf_die "$file line $n: unknown key $key."
    [ -z "${seen[$key]+x}" ] || conf_die "$file line $n: $key is set twice."
    seen[$key]=1
    if [ -z "$value" ] && [ -z "${required[$key]+x}" ]; then
      printf -v "$key" '%s' ''
      continue
    fi
    [[ $value =~ ^(${pattern[$key]})$ ]] || conf_die "$file line $n: $key has a value that isn't allowed."
    printf -v "$key" '%s' "$value"
  done <"$file"
  for key in "${!pattern[@]}"; do
    if [ -z "${seen[$key]+x}" ]; then
      [ -z "${required[$key]+x}" ] || conf_die "$file: $key is missing."
      printf -v "$key" '%s' ''
    fi
  done
}

# conf_check_owner <file>: refuses a file that root doesn't own, or that group or
# others can write, because whoever can change it can change what root does.
conf_check_owner() {
  local owner mode
  owner=$(stat -c '%u' -- "$1") && mode=$(stat -c '%a' -- "$1") ||
    conf_die "can't read the owner of $1."
  [ "$owner" = 0 ] || conf_die "$1 must be owned by root."
  [[ $mode =~ ^[0-7]{3,4}$ ]] || conf_die "can't read the mode of $1."
  (((8#$mode & 8#022) == 0)) || conf_die "$1 must not be writable by group or others (chmod 0644)."
}

# Patterns shared by the setup scripts.
CONF_IPV4='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}'
CONF_CIDR4="$CONF_IPV4/(8|9|[12][0-9]|30)"
# shellcheck disable=SC2034 # used by nightshift-setup
CONF_USER='[a-z_][a-z0-9_-]{0,31}'

# ipv4_int <a.b.c.d>: prints the address as an integer. Validates first.
ipv4_int() {
  [[ $1 =~ ^$CONF_IPV4$ ]] || return 1
  local IFS=.
  # shellcheck disable=SC2086
  set -- $1
  echo $((($1 << 24) + ($2 << 16) + ($3 << 8) + $4))
}

# cidr4_check <cidr>: true when it is a.b.c.d/n with the host bits all zero.
cidr4_check() {
  [[ $1 =~ ^$CONF_CIDR4$ ]] || return 1
  local ip=${1%/*} bits=${1#*/} n mask
  n=$(ipv4_int "$ip") || return 1
  mask=$(((0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF))
  (((n & mask) == n))
}

# ipv4_in_cidr <ip> <cidr>: true when the address is inside the (valid) range.
ipv4_in_cidr() {
  cidr4_check "$2" || return 1
  local n net bits=${2#*/} mask
  n=$(ipv4_int "$1") || return 1
  net=$(ipv4_int "${2%/*}") || return 1
  mask=$(((0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF))
  (((n & mask) == net))
}
