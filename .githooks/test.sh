#!/bin/sh
# Tests for the git hooks in this folder.
#
#   sh .githooks/test.sh              every section
#   sh .githooks/test.sh pre-commit   only the named sections: commit-msg,
#                                     pre-commit, history, wired, pre-push (or
#                                     one part of them: history-commit,
#                                     history-push, pre-push-main,
#                                     pre-push-baseline, pre-push-outgoing,
#                                     pre-push-release), modes
#
# Each case runs in a throwaway repository under a temporary directory, with the
# user's and the system's git config and the user's GnuPG keys shut out, and a
# throwaway bare repository as its remote, filled with fetch. Nothing is pushed:
# pre-push is called directly, or through `git hook run`, with the input git would
# give it. gitleaks is replaced by a stand-in, so every case runs where it isn't
# installed. A setup step that fails stops the run, so no case checks the wrong
# state. Only `modes` looks at this checkout, and only reads its index.

set -u

sections=$*
# want <section>: true when that section was asked for, or when none were.
want() {
  [ -z "$sections" ] && return 0
  for s in $sections; do
    case $1 in
      "$s" | "$s"-*) return 0 ;;
    esac
  done
  return 1
}

hooks=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
work=$(mktemp -d) || exit 1
trap 'cd / && rm -rf "$work"' EXIT
trap 'exit 130' HUP INT TERM

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_PREFIX GIT_CONFIG \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_TEMPLATE_DIR GIT_REPLACE_REF_BASE \
  GIT_GRAFT_FILE GIT_NO_REPLACE_OBJECTS GIT_CEILING_DIRECTORIES GIT_TRACE \
  GIT_TRACE_PACKET GIT_TRACE_PERFORMANCE GIT_TRACE_SETUP GIT_AUTHOR_NAME \
  GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL \
  GIT_COMMITTER_DATE
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$work/gitconfig"
export HOME="$work/home"
export GNUPGHOME="$work/gnupg"
mkdir -p "$HOME" "$GNUPGHOME" "$work/bin" "$work/badtr" "$work/noawk" "$work/toolshim" &&
  chmod 700 "$GNUPGHOME" || exit 1
cat >"$GIT_CONFIG_GLOBAL" <<'EOF'
[user]
	name = Test User
	email = test@example.com
[init]
	defaultBranch = main
[commit]
	gpgsign = false
[advice]
	detachedHead = false
	graftFileDeprecated = false
EOF

zero=0000000000000000000000000000000000000000
base_path=$PATH

# A stand-in for gitleaks: it records its arguments, where it ran and whether
# replace objects were off, and exits with $STUB_EXIT.
cat >"$work/bin/gitleaks" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >>"$STUB_LOG"
printf 'prefix=%s\nno-replace=%s\n' "$(git rev-parse --show-prefix)" \
  "${GIT_NO_REPLACE_OBJECTS-unset}" >>"$STUB_ENV"
exit "${STUB_EXIT:-0}"
EOF
chmod +x "$work/bin/gitleaks"
stub_path="$work/bin:$base_path"
STUB_LOG="$work/gitleaks.log"
STUB_ENV="$work/gitleaks.env"
STUB_EXIT=0
export STUB_LOG STUB_ENV STUB_EXIT

# A PATH without gitleaks, for the "not installed" cases.
nogl_path=$base_path
hide_ok=yes
real=$(command -v gitleaks 2>/dev/null) || real=
if [ -n "$real" ]; then
  nogl_path=$(printf '%s\n' "$base_path" | tr ':' '\n' |
    grep -vxF -- "$(dirname -- "$real")" | paste -s -d : -)
  if env PATH="$nogl_path" sh -c 'command -v gitleaks' >/dev/null 2>&1 ||
    ! env PATH="$nogl_path" sh -c 'command -v git' >/dev/null 2>&1; then
    hide_ok=no
  fi
fi
if [ "$hide_ok" = no ]; then
  echo "test.sh: gitleaks ($real) shares a folder with git, so it can't be hidden for the" \
    "cases that run without it, and they would run the real scanner. Install it in its own folder." >&2
  exit 1
fi

# A tr that always fails, to check that a failure in the path pipeline is caught.
cat >"$work/badtr/tr" <<'EOF'
#!/bin/sh
exit 3
EOF
chmod +x "$work/badtr/tr"
badtr_path="$work/badtr:$nogl_path"

# grep, cut and sort that fail one chosen call ($SHIM_FAIL), and run the real tool
# otherwise. grep fails only where pre-push filters the signatures, since commit-msg
# runs grep too.
for tool in grep cut sort; do
  real_tool=$(command -v "$tool") || exit 1
  case $tool in
    grep) when='case "$*" in "-v ^G "*) [ "${SHIM_FAIL-}" = grep-signatures ] && exit 2 ;; esac' ;;
    *) when="[ \"\${SHIM_FAIL-}\" = $tool ] && exit 3" ;;
  esac
  printf '#!/bin/sh\n%s\nexec "%s" "$@"\n' "$when" "$real_tool" >"$work/toolshim/$tool" &&
    chmod +x "$work/toolshim/$tool" || exit 1
done
tool_path="$work/toolshim:$nogl_path"

# A git that fails one chosen call ($SHIM_FAIL) and runs the real git otherwise.
real_git=$(command -v git) || exit 1
mkdir -p "$work/gitshim" || exit 1
cat >"$work/gitshim/git" <<EOF
#!/bin/sh
case "\$*" in
  *for-each-ref*refs/replace/*) [ "\${SHIM_FAIL-}" = for-each-ref ] && exit 3 ;;
  *--git-path\ info/grafts*) [ "\${SHIM_FAIL-}" = git-path ] && exit 3 ;;
  *diff\ --cached\ --name-only*) [ "\${SHIM_FAIL-}" = diff-cached ] && exit 3 ;;
  *diff-tree\ -r\ -m*) [ "\${SHIM_FAIL-}" = diff-tree ] && exit 3 ;;
  *log\ -1\ --format=%B*) [ "\${SHIM_FAIL-}" = log-message ] && exit 3 ;;
  *log\ --first-parent\ --format=%G*) [ "\${SHIM_FAIL-}" = log-signatures ] && exit 3 ;;
  *rev-parse\ --is-shallow-repository*) [ "\${SHIM_FAIL-}" = is-shallow ] && exit 3 ;;
  *cat-file\ -t\ *) [ "\${SHIM_FAIL-}" = cat-file-type ] && exit 3 ;;
  *cat-file\ tag\ *)
    [ "\${SHIM_FAIL-}" = cat-file-tag ] && exit 3
    # a tag whose object line isn't a hash
    if [ "\${SHIM_FAIL-}" = tag-object ]; then
      "$real_git" "\$@" | sed '1s/^object .*/object not-a-hash/'
      exit 0
    fi
    ;;
esac
exec "$real_git" "\$@"
EOF
chmod +x "$work/gitshim/git"
shim_path="$work/gitshim:$nogl_path"

# An ssh-keygen that vouches for every signature, set by a repository's own config.
cat >"$work/fake-ssh-keygen" <<'EOF'
#!/bin/sh
case "$*" in
  *find-principals*) echo "test@example.com" ;;
  *verify*) cat >/dev/null; echo 'Good "git" signature for test@example.com with ED25519 key SHA256:fake' ;;
esac
exit 0
EOF
chmod +x "$work/fake-ssh-keygen"
fake_keygen=$(cygpath -m "$work/fake-ssh-keygen" 2>/dev/null) || fake_keygen="$work/fake-ssh-keygen"

# A gpg (or gpgsm) that signs anything and vouches for every signature, for a
# repository's own gpg.program or gpg.x509.program. $FAKE_ARMOR picks the armor.
cat >"$work/fake-gpg" <<'EOF'
#!/bin/sh
cat >/dev/null
case "$*" in
  *--verify*)
    echo '[GNUPG:] NEWSIG'
    echo '[GNUPG:] GOODSIG 0123456789ABCDEF Test User <test@example.com>'
    echo '[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 2026-11-23 1700000000 0 4 0 22 8 00 0123456789ABCDEF0123456789ABCDEF01234567'
    echo '[GNUPG:] TRUST_ULTIMATE 0 pgp'
    ;;
  *)
    printf '%s\n' "-----BEGIN ${FAKE_ARMOR:-PGP SIGNATURE}-----" fake "-----END ${FAKE_ARMOR:-PGP SIGNATURE}-----"
    printf '\n[GNUPG:] SIG_CREATED D 22 8 00 1700000000 0123456789ABCDEF\n' >&2
    ;;
esac
exit 0
EOF
chmod +x "$work/fake-gpg"
fake_gpg=$(cygpath -m "$work/fake-gpg" 2>/dev/null) || fake_gpg="$work/fake-gpg"

# The hooks without never-commit.awk, for the error branches.
cp "$hooks/pre-commit" "$hooks/pre-push" "$hooks/real-history.sh" "$hooks/commit-msg" \
  "$work/noawk/" || exit 1

# Throwaway SSH keys: one allowed signer, and one stranger.
ssh-keygen -q -t ed25519 -N '' -C signer -f "$work/key" </dev/null || exit 1
ssh-keygen -q -t ed25519 -N '' -C stranger -f "$work/otherkey" </dev/null || exit 1
printf 'test@example.com %s\n' "$(cut -d ' ' -f 1,2 "$work/key.pub")" >"$work/allowed_signers"

passed=0
failed=0
skipped=0
ok() {
  passed=$((passed + 1))
  printf 'ok    %s\n' "$1"
}
not_ok() {
  failed=$((failed + 1))
  printf 'FAIL  %s\n' "$1"
  if [ -s "$work/out" ]; then sed 's/^/      | /' "$work/out"; fi
}
skip() {
  skipped=$((skipped + 1))
  printf 'skip  %s\n' "$1"
}

# run <command...>: runs it, keeps its output in $work/out and its status in $rc.
run() {
  "$@" >"$work/out" 2>&1
  rc=$?
}
# refused: the hooks refuse with exit 1. Any other failure (a crash, a syntax
# error) is a broken hook, not a refusal.
refused() {
  name=$1
  shift
  run "$@"
  if [ "$rc" -eq 1 ]; then ok "$name"; else not_ok "$name (expected a refusal, exit 1; got $rc)"; fi
}
accepted() {
  name=$1
  shift
  run "$@"
  if [ "$rc" -eq 0 ]; then ok "$name"; else not_ok "$name (expected exit 0, got $rc)"; fi
}
# must <command...>: a setup step. If it fails, the run stops.
must() {
  "$@" || { echo "setup failed: $*" >&2; exit 1; }
}
# said <name> <text>: the last command run printed this text.
said() {
  if grep -qF -- "$2" "$work/out"; then ok "$1"; else not_ok "$1 (the output lacks: $2)"; fi
}
# exactly <name> <file> <line...>: the file holds exactly these lines.
exactly() {
  name=$1
  file=$2
  shift 2
  printf '%s\n' "$@" >"$work/expected"
  if cmp -s "$work/expected" "$file"; then
    ok "$name"
  else
    not_ok "$name (got: $(tr '\n' ' ' <"$file"))"
  fi
}

n=0
# new_repo: creates an empty repository, and an empty bare one as its remote
# ($remote), and moves into the first.
new_repo() {
  n=$((n + 1))
  remote="$work/remote$n.git"
  git init -q --bare "$remote" && git init -q "$work/repo$n" && cd "$work/repo$n" || exit 1
}
# remote_has <commit> [branch]: the remote gets that commit as refs/heads/<branch>
# (develop by default). It is copied with a fetch into the bare repository.
remote_has() {
  sha=$(git rev-parse --verify "$1^{commit}") &&
    git update-ref refs/test/for-remote "$sha" &&
    git -C "$remote" fetch -q "$(pwd)" "+refs/test/for-remote:refs/heads/${2:-develop}" &&
    git update-ref -d refs/test/for-remote ||
    { echo "setup failed: remote_has $1" >&2; exit 1; }
}
# stage <path>: creates the file, with its folders, and force-adds it.
stage() {
  mkdir -p "$(dirname -- "$1")" && printf 'x\n' >"$1" && git add -f -- "$1" ||
    { echo "setup failed: stage $1" >&2; exit 1; }
}
# fixture_commit <message> [git commit options...]: a setup commit, hooks off.
fixture_commit() {
  m=$1
  shift
  git commit -q --no-verify --allow-empty -m "$m" "$@" </dev/null ||
    { echo "setup failed: commit $m" >&2; exit 1; }
}
# set_baseline <text> [git commit options...]: commits .githooks/signed-baseline
# holding exactly <text>.
set_baseline() {
  mkdir -p .githooks && printf '%s' "$1" >.githooks/signed-baseline &&
    git add .githooks/signed-baseline || { echo "setup failed: set_baseline" >&2; exit 1; }
  shift
  fixture_commit "set the baseline" "$@"
}
# signing_repo: a new repository that signs with the allowed throwaway key.
signing_repo() {
  new_repo
  must git config gpg.format ssh
  must git config user.signingkey "$work/key"
  must git config gpg.ssh.allowedSignersFile "$work/allowed_signers"
}

cm() { sh "$hooks/commit-msg" "$1"; }
pc() { env PATH="$nogl_path" sh "$hooks/pre-commit"; }
pc_stub() { env PATH="$stub_path" sh "$hooks/pre-commit"; }
# pp <lines...>: pre-push for a push to the test repo's remote, gitleaks missing.
pp() {
  printf '%s\n' "$@" | env PATH="$nogl_path" sh "$hooks/pre-push" origin "$remote"
}
pp_stub() {
  printf '%s\n' "$@" | env PATH="$stub_path" sh "$hooks/pre-push" origin "$remote"
}
# pp_with <PATH> <hook file> <lines...>: pre-push with another PATH or hook copy.
pp_with() {
  path=$1
  hook=$2
  shift 2
  printf '%s\n' "$@" | env PATH="$path" sh "$hook" origin "$remote"
}
# pp_env <NAME=value> <lines...>: pre-push with one more variable set.
pp_env() {
  setting=$1
  shift
  printf '%s\n' "$@" | env "$setting" PATH="$nogl_path" sh "$hooks/pre-push" origin "$remote"
}
# pp_shim <git call to fail> <lines...>: pre-push with the git shim failing that call.
pp_shim() {
  fail=$1
  shift
  printf '%s\n' "$@" | env SHIM_FAIL="$fail" PATH="$shim_path" sh "$hooks/pre-push" origin "$remote"
}
# pp_tool <tool call to fail> <lines...>: pre-push with the grep/cut/sort shims.
pp_tool() {
  fail=$1
  shift
  printf '%s\n' "$@" | env SHIM_FAIL="$fail" PATH="$tool_path" sh "$hooks/pre-push" origin "$remote"
}
# pp_to <url> <lines...>: pre-push for a push to another URL.
pp_to() {
  url=$1
  shift
  printf '%s\n' "$@" | env PATH="$nogl_path" sh "$hooks/pre-push" origin "$url"
}

# Attribution samples. The longer forms are split so that this file never holds
# them whole.
trailer="Co-Authored-By: Claude <noreply@anthropic.com>"
gen1="Generated with"
gen2="[Claude Code](https://claude.com/claude-code)"
session_url="https://claude.ai/code/""session_0123456789"

if want commit-msg; then
echo "commit-msg"
printf '%s\n' "Add the hooks" "" "$trailer" >"$work/m1"
refused "refuses a Co-Authored-By Claude trailer" cm "$work/m1"
printf '%s\n' "Add the hooks" "" "co-authored-by: claude opus <noreply@example.com>" >"$work/m2"
refused "refuses the trailer in lower case" cm "$work/m2"
printf '%s\n' "Add the hooks" "" "Co-authored-by: Helper <helper@anthropic.com>" >"$work/m3"
refused "refuses a co-author at anthropic.com" cm "$work/m3"
printf '%s\n' "Add the hooks" "" "Claude-Session: https://example.invalid/s/1" >"$work/m4"
refused "refuses a Claude-Session trailer" cm "$work/m4"
printf '%s\n' "Add the hooks" "" "$gen1 $gen2" >"$work/m5"
refused "refuses a generated-with line" cm "$work/m5"
printf '%s\n' "Add the hooks" "" "$gen1 claude code" >"$work/m6"
refused "refuses a generated-with line without the link" cm "$work/m6"
printf '%s\n' "Add the hooks" "" "* $gen1 $gen2" >"$work/m11"
refused "refuses a generated-with line with something before it" cm "$work/m11"
printf '%s\n' "Add the hooks" "" "Details: $session_url" >"$work/m7"
refused "refuses a session link anywhere in the message" cm "$work/m7"
printf 'Add the hooks\r\n\r\n%s\r\n' "$trailer" >"$work/m8"
refused "refuses the trailer with CRLF line endings" cm "$work/m8"
printf '%s\n' "Fix the Claude API timeout in the on-call agent" "" "Retries now back off." >"$work/m9"
accepted "accepts a message that only mentions Claude" cm "$work/m9"
printf '%s\n' "Pair on the deploy CLI" "" "Co-authored-by: Alice Example <alice@example.com>" >"$work/m10"
accepted "accepts a human co-author" cm "$work/m10"
refused "refuses when the message file is missing" cm "$work/does-not-exist"
refused "refuses when no message file is given" sh "$hooks/commit-msg"
fi

if want pre-commit; then
echo "pre-commit"
for path in "private/notes.md" "Private/notes.md" "PRIVATE/notes.md" "docs/private/notes.md" \
  "private/café.md" "private/my notes.md" "secrets/token.txt" "stacks/edge/secrets/creds.json" \
  ".env" "deploy/.env" "prod.env" ".ENV" ".env.local" ".env.production" "notes.local.md" \
  ".claude/settings.local.json" "private/.env.example" "secrets/.env.example" \
  "deploy/server.key" "certs/site.pem" "id_ed25519" "keys/id_rsa.pub" "home/.ssh/id_ecdsa"; do
  new_repo
  stage "$path"
  refused "refuses $path" pc
done
for path in ".env.example" "deploy/.env.example" "x.env.example" "docs/private-notes.md" \
  "docs/secrets.md" "config/environment.ts" "stacks/edge/private" "docs/keys.md" \
  "host/setup/keyring-notes.md"; do
  new_repo
  stage "$path"
  accepted "accepts $path" pc
done

new_repo
stage "README.md"
stage "private/a.md"
stage "docs/b.md"
refused "refuses when one of several staged paths is private" pc
said "names the private path" "private/a.md"

new_repo
stage "private/old.md"
fixture_commit "a private file committed by mistake"
printf 'more\n' >>private/old.md && git add -f -- private/old.md ||
  { echo "setup failed: edit private/old.md" >&2; exit 1; }
refused "refuses an edit to a private file that is already committed" pc
said "... and names it" "private/old.md"
git rm -q --cached -- private/old.md || { echo "setup failed: git rm" >&2; exit 1; }
accepted "accepts removing a committed private file" pc

new_repo
stage "README.md"
refused "a failing git diff can't pass for no bad paths" \
  env SHIM_FAIL=diff-cached PATH="$shim_path" sh "$hooks/pre-commit"
said "... and the hook says it could not list them" "could not list the staged files"
accepted "... while the same shim, failing nothing, lets the commit through" \
  env SHIM_FAIL=none PATH="$shim_path" sh "$hooks/pre-commit"

new_repo
stage "README.md"
if [ "$hide_ok" = yes ]; then
  accepted "with gitleaks missing, a clean commit goes through" pc
  said "... with a warning that nothing was scanned" "gitleaks is not installed"
else
  skip "gitleaks missing: it can't be hidden from PATH here"
fi
: >"$STUB_LOG"
: >"$STUB_ENV"
accepted "with a clean gitleaks scan, the commit goes through" pc_stub
exactly "gitleaks gets exactly: git --pre-commit --staged --redact --no-banner --verbose" \
  "$STUB_LOG" git --pre-commit --staged --redact --no-banner --verbose
exactly "... at the top of the repository, with replace objects off" "$STUB_ENV" "prefix=" "no-replace=1"
must mkdir -p sub
: >"$STUB_ENV"
accepted "run from a subfolder, the commit goes through" \
  sh -c 'cd sub && env PATH="$1" sh "$2/pre-commit"' sh "$stub_path" "$hooks"
exactly "... and gitleaks still runs at the top" "$STUB_ENV" "prefix=" "no-replace=1"
refused "a gitleaks finding stops the commit" env PATH="$stub_path" STUB_EXIT=1 sh "$hooks/pre-commit"
refused "a gitleaks error stops the commit" env PATH="$stub_path" STUB_EXIT=2 sh "$hooks/pre-commit"

new_repo
stage "private/a.md"
: >"$STUB_LOG"
refused "with gitleaks installed, a private path is still refused" pc_stub
if [ -s "$STUB_LOG" ]; then not_ok "... before gitleaks runs"; else ok "... before gitleaks runs"; fi
if [ "$hide_ok" = yes ]; then
  refused "with gitleaks missing, a private path is still refused" pc
fi
refused "a failing tr can't hide a private path" env PATH="$badtr_path" sh "$hooks/pre-commit"
said "... and the hook says it could not check" "could not check"

new_repo
stage "README.md"
refused "a missing never-commit.awk stops the commit" env PATH="$nogl_path" sh "$work/noawk/pre-commit"
said "... and the hook says it could not check" "could not check"
must mkdir -p "$work/norepo"
cd "$work/norepo" || exit 1
if git rev-parse --git-dir >/dev/null 2>&1; then
  skip "outside a repository: the temp folder is inside one here"
else
  refused "outside a repository, pre-commit refuses" pc
fi
fi

if want history-commit; then
echo "history: pre-commit sees the real objects"
new_repo
stage "README.md"
fixture_commit "clean"
clean=$(git rev-parse HEAD)
must git switch -q -c holder
stage "private/a.md"
fixture_commit "a commit that holds a private file"
holder=$(git rev-parse HEAD)
must git switch -q main
git replace "$clean" "$holder" || { echo "setup failed: git replace" >&2; exit 1; }
stage "private/a.md"
refused "a replace ref that makes HEAD look like it already has the private file is refused" pc
said "... and refs/replace/ is named" "refs/replace/"

new_repo
stage "README.md"
refused "GIT_REPLACE_REF_BASE in the environment stops a commit" \
  env GIT_REPLACE_REF_BASE=refs/elsewhere/ PATH="$nogl_path" sh "$hooks/pre-commit"
fixture_commit "first"
must mkdir -p .git/info
printf '%s\n' "$(git rev-parse HEAD)" >.git/info/grafts
refused "a graft file stops a commit" pc
said "... and is named" "graft"
rm -f .git/info/grafts
accepted "... and without it the commit goes through" pc
refused "GIT_GRAFT_FILE in the environment stops a commit" \
  env GIT_GRAFT_FILE="$work/no-such-grafts" PATH="$nogl_path" sh "$hooks/pre-commit"
said "... and the hook names the variable" "GIT_GRAFT_FILE is set"
refused "replace refs that can't be listed stop a commit" \
  env SHIM_FAIL=for-each-ref PATH="$shim_path" sh "$hooks/pre-commit"
said "... and the hook says so" "could not list refs/replace/"
refused "a graft file that can't be looked for stops a commit" \
  env SHIM_FAIL=git-path PATH="$shim_path" sh "$hooks/pre-commit"
said "... and the hook says so" "could not find the repository's graft file"
accepted "... and with nothing failing, the shim lets the commit through" \
  env SHIM_FAIL=none PATH="$shim_path" sh "$hooks/pre-commit"
fi

if want history-push; then
echo "history: pre-push sees the real objects"
new_repo
fixture_commit "first"
start=$(git rev-parse HEAD)
remote_has "$start" develop
stage "private/notes.md"
fixture_commit "add my notes"
bad=$(git rev-parse HEAD)
must git switch -q -c decoy "$start"
fixture_commit "add my notes"
decoy=$(git rev-parse HEAD)
must git switch -q main
git replace "$bad" "$decoy" || { echo "setup failed: git replace" >&2; exit 1; }
refused "a replace ref that swaps an outgoing commit for a clean one is refused" \
  pp "refs/heads/develop $bad refs/heads/develop $start"
said "... and refs/replace/ is named" "refs/replace/"
must git replace -d "$bad" >/dev/null
refused "... and without it, the real commit is refused for its private file" \
  pp "refs/heads/develop $bad refs/heads/develop $start"
said "... which is named" "private/notes.md"

new_repo
fixture_commit "first"
start=$(git rev-parse HEAD)
remote_has "$start" develop
stage "README.md"
fixture_commit "clean work"
clean=$(git rev-parse HEAD)
refused "GIT_REPLACE_REF_BASE in the environment stops a push" \
  pp_env GIT_REPLACE_REF_BASE=refs/elsewhere/ "refs/heads/develop $clean refs/heads/develop $start"
said "... and the hook names the variable" "GIT_REPLACE_REF_BASE is set"
refused "a shallow check that fails stops a push" \
  pp_shim is-shallow "refs/heads/develop $clean refs/heads/develop $start"
said "... and says git could not tell" "could not tell"
accepted "... while the same shim, failing nothing, lets the push through" \
  pp_shim none "refs/heads/develop $clean refs/heads/develop $start"

new_repo
fixture_commit "first"
start=$(git rev-parse HEAD)
remote_has "$start" develop
stage "private/notes.md"
fixture_commit "add my notes"
must git rm -q -- private/notes.md
fixture_commit "remove my notes again"
tip=$(git rev-parse HEAD)
must mkdir -p .git/info
printf '%s %s\n' "$tip" "$start" >"$work/grafts"
cp "$work/grafts" .git/info/grafts
refused "a graft that hides an outgoing commit is refused" \
  pp "refs/heads/develop $tip refs/heads/develop $start"
said "... and is named" "graft"
rm -f .git/info/grafts
# a path git for Windows reads as it is, so the graft really applies without the check
grafts_file=$(cygpath -m "$work/grafts" 2>/dev/null) || grafts_file="$work/grafts"
refused "GIT_GRAFT_FILE in the environment stops a push" \
  pp_env GIT_GRAFT_FILE="$grafts_file" "refs/heads/develop $tip refs/heads/develop $start"
said "... and the hook names the variable" "GIT_GRAFT_FILE is set"
printf '%s\n' "$tip" >.git/shallow
refused "a shallow repository stops a push" pp "refs/heads/develop $tip refs/heads/develop $start"
said "... and says so" "shallow"
rm -f .git/shallow
refused "with none of these, the commit that added the private file is found" \
  pp "refs/heads/develop $tip refs/heads/develop $start"
said "... and named" "private/notes.md"
fi

if want wired; then
echo "hooks wired through core.hooksPath"
new_repo
must git config core.hooksPath "$hooks"
stage "private/a.md"
refused "git commit runs pre-commit and refuses a private path" \
  env PATH="$nogl_path" git commit -q -m "Add notes"
if git rev-parse -q --verify HEAD >/dev/null; then
  not_ok "... and nothing was committed"
else
  ok "... and nothing was committed"
fi
new_repo
must git config core.hooksPath "$hooks"
stage "a.txt"
refused "git commit runs commit-msg and refuses an attribution trailer" \
  env PATH="$nogl_path" git commit -q -m "Add a" -m "$trailer"
if git rev-parse -q --verify HEAD >/dev/null; then
  not_ok "... and nothing was committed"
else
  ok "... and nothing was committed"
fi
accepted "a clean git commit goes through both hooks" env PATH="$nogl_path" git commit -q -m "Add a"

must git switch -q -c feature/z
stage "private/z.md"
fixture_commit "a private file on a branch"
must git switch -q main
before=$(git rev-parse HEAD)
refused "git merge runs pre-merge-commit and refuses a private path" \
  env PATH="$nogl_path" git merge -q --no-ff -m "Merge feature/z" feature/z
if [ "$(git rev-parse HEAD)" = "$before" ]; then
  ok "... and nothing was merged"
else
  not_ok "... and nothing was merged"
fi
git merge --abort >/dev/null 2>&1

new_repo
must git config core.hooksPath "$hooks"
stage "a.txt"
env PATH="$nogl_path" git commit -q -m "Add a" </dev/null 2>/dev/null ||
  { echo "setup failed" >&2; exit 1; }
must git switch -q -c feature/y
stage "docs/y.md"
env PATH="$nogl_path" git commit -q -m "Add y" </dev/null 2>/dev/null ||
  { echo "setup failed" >&2; exit 1; }
must git switch -q main
accepted "a clean merge goes through pre-merge-commit" \
  env PATH="$nogl_path" git merge -q --no-ff -m "Merge feature/y" feature/y

# commit -a and commit -- <path> build their own index and hand the hooks its name in
# GIT_INDEX_FILE, so pre-commit must read that one.
new_repo
must git config core.hooksPath "$hooks"
stage "private/old.md"
stage "README.md"
fixture_commit "a private file committed by mistake"
before=$(git rev-parse HEAD)
printf 'more\n' >>private/old.md || { echo "setup failed: edit private/old.md" >&2; exit 1; }
refused "git commit -a runs pre-commit on the index it builds and refuses an edit to a private file" \
  env PATH="$nogl_path" git commit -q -a -m "Edit the notes"
refused "... and so does git commit -- <path>" \
  env PATH="$nogl_path" git commit -q -m "Edit the notes" -- private/old.md
if [ "$(git rev-parse HEAD)" = "$before" ]; then
  ok "... and nothing was committed"
else
  not_ok "... and nothing was committed"
fi
must git checkout -q -- private/old.md
printf 'more\n' >>README.md || { echo "setup failed: edit README.md" >&2; exit 1; }
accepted "git commit -a with a clean edit goes through" \
  env PATH="$nogl_path" git commit -q -a -m "Edit the readme"

new_repo
must git config core.hooksPath "$hooks"
fixture_commit "first"
start=$(git rev-parse HEAD)
remote_has "$start" develop
stage "private/notes.md"
fixture_commit "add my notes"
printf '%s\n' "refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $start" >.git/push-input
refused "git hook run pre-push finds the hook through core.hooksPath and refuses a private path" \
  env PATH="$nogl_path" git hook run --to-stdin=.git/push-input pre-push -- \
  origin "$remote"
said "... and names it" "private/notes.md"
must git switch -q -c clean "$start"
stage "docs/clean.md"
fixture_commit "clean work"
printf '%s\n' "refs/heads/clean $(git rev-parse HEAD) refs/heads/clean $zero" >.git/push-input
accepted "... and lets a clean push through" \
  env PATH="$nogl_path" git hook run --to-stdin=.git/push-input pre-push -- \
  origin "$remote"
fi

if want pre-push-main; then
echo "pre-push: signatures on main"
signing_repo
set_baseline ""
first=$(git rev-parse HEAD)
fixture_commit "the baseline"
base=$(git rev-parse HEAD)
set_baseline "$base
" -S
pub=$(git rev-parse HEAD)
remote_has "$pub" main
fixture_commit "unsigned work on main"
tip=$(git rev-parse HEAD)

refused "an unsigned commit after the published baseline is refused" \
  pp "refs/heads/main $tip refs/heads/main $pub"
said "... and listed" "$(git rev-parse --short "$tip")"
: >.githooks/signed-baseline
refused "an empty baseline in the working tree changes nothing" \
  pp "refs/heads/main $tip refs/heads/main $pub"
must git checkout -q -- .githooks/signed-baseline

must git reset -q --hard "$pub"
set_baseline ""
refused "an unsigned commit can't empty the published baseline" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $pub"
must git reset -q --hard "$pub"
set_baseline "" -S
accepted "... a signed one can" pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $pub"
must git reset -q --hard "$pub"
must git rm -q -- .githooks/signed-baseline
fixture_commit "remove the baseline file"
refused "an unsigned commit can't delete the published baseline" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $pub"
said "... and it is listed as needing a signature" "needs a good signature"
must git reset -q --hard "$pub"
fixture_commit "unsigned work the new baseline would skip"
skipped_over=$(git rev-parse HEAD)
set_baseline "$skipped_over
" -S
refused "a signed commit can't move the baseline past an unsigned one before it" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $pub"
said "... which is listed" "$(git rev-parse --short "$skipped_over")"

must git reset -q --hard "$pub"
git -c user.signingkey="$work/otherkey" commit -q --no-verify --allow-empty -S \
  -m "signed with a key that isn't allowed" </dev/null || { echo "setup failed" >&2; exit 1; }
refused "a commit signed with a key that isn't allowed is refused" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $pub"
must git config gpg.ssh.program "$fake_keygen"
if [ "$(git log -1 --format=%G? 2>/dev/null)" = G ]; then
  ok "(control) without a pin, the repo's fake ssh-keygen does make git call it good"
else
  not_ok "(control) without a pin, the repo's fake ssh-keygen does make git call it good"
fi
refused "... also when the repo's config names a program that vouches for any signature" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $pub"
must git config --unset gpg.ssh.program

# git picks the verifier from the signature's armor, so each program is pinned.
for kind in openpgp x509; do
  if [ "$kind" = x509 ]; then armor="SIGNED MESSAGE" key=gpg.x509.program; else
    armor="PGP SIGNATURE" key=gpg.program; fi
  must git reset -q --hard "$pub"
  FAKE_ARMOR=$armor git -c gpg.format=$kind -c "$key=$fake_gpg" -c user.signingkey=0123456789ABCDEF \
    commit -q --no-verify --allow-empty -S -m "signed by a fake $kind program" </dev/null ||
    { echo "setup failed: a fake $kind signature" >&2; exit 1; }
  must git config "$key" "$fake_gpg"
  if [ "$(git log -1 --format=%G? 2>/dev/null)" = G ]; then
    ok "(control) without a pin, the repo's fake $kind program does make git call it good"
  else
    not_ok "(control) without a pin, the repo's fake $kind program does make git call it good"
  fi
  refused "... and an $kind signature is refused when the repo's config names a program that vouches for it" \
    pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $pub"
  must git config --unset "$key"
done

must git reset -q --hard "$pub"
fixture_commit "a signed commit" -S
good=$(git rev-parse HEAD)
accepted "a commit with a good signature after the baseline goes through" \
  pp "refs/heads/main $good refs/heads/main $pub"
refused "a grep that fails on the signatures can't pass for all signed" \
  pp_tool grep-signatures "refs/heads/main $good refs/heads/main $pub"
said "... and the hook says it could not check them" "could not check the signatures on main"
accepted "... while the same shim, failing nothing, lets it through" \
  pp_tool none "refs/heads/main $good refs/heads/main $pub"
refused "signatures that can't be read are refused" \
  pp_shim log-signatures "refs/heads/main $good refs/heads/main $pub"
said "... and the hook says so" "could not read the signatures on main"
accepted "... while the git shim, failing nothing, lets it through" \
  pp_shim none "refs/heads/main $good refs/heads/main $pub"
must git config --unset gpg.ssh.allowedSignersFile
refused "without gpg.ssh.allowedSignersFile the signature can't be checked, so it's refused" \
  pp "refs/heads/main $good refs/heads/main $pub"
said "... with a hint" "allowedSignersFile is not set"
must git config gpg.ssh.allowedSignersFile "$work/allowed_signers"

must git reset -q --hard "$pub"
must git switch -q -c develop
fixture_commit "feature work, unsigned"
dev=$(git rev-parse HEAD)
must git switch -q main
git merge -q --no-ff -S -m "Merge branch 'develop'" develop </dev/null ||
  { echo "setup failed: signed merge" >&2; exit 1; }
accepted "a signed merge covers the unsigned commits it brings in" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $pub"
must git reset -q --hard "$pub"
git merge -q --ff-only develop </dev/null || { echo "setup failed: fast-forward" >&2; exit 1; }
refused "fast-forwarding main to unsigned commits is refused" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $pub"

accepted "pushing main at the signed commit that records the baseline goes through" \
  pp "refs/heads/main $pub refs/heads/main $base"
refused "a main that doesn't contain the published baseline is refused" \
  pp "refs/heads/main $first refs/heads/main $pub"
refused "pushing develop to main (develop:main) gets the main checks" \
  pp "refs/heads/develop $dev refs/heads/main $pub"
refused "the main checks ignore letter case in the ref name" \
  pp "refs/heads/develop $dev refs/heads/MAIN $pub"
accepted "unsigned commits on develop go through" pp "refs/heads/develop $dev refs/heads/develop $pub"
refused "one bad ref stops the whole push" \
  pp "refs/heads/develop $dev refs/heads/develop $pub" "refs/heads/develop $dev refs/heads/main $pub"
refused "... also when the bad ref comes first" \
  pp "refs/heads/develop $dev refs/heads/main $pub" "refs/heads/develop $dev refs/heads/develop $pub"
refused "deleting main is refused" pp "(delete) $zero refs/heads/main $pub"
accepted "deleting another branch is allowed" pp "(delete) $zero refs/heads/feature/old $pub"
refused "input that isn't a commit hash is refused" pp "refs/heads/main not-a-sha refs/heads/main $pub"
refused "a ref name in place of a hash is refused" pp "refs/heads/develop HEAD refs/heads/develop $pub"
refused "a remote main that isn't in this repository is refused" \
  pp "refs/heads/main $good refs/heads/main 1111111111111111111111111111111111111111"
said "... with a hint to fetch" "Fetch"
fi

if want pre-push-baseline; then
echo "pre-push: the baseline is read from main"
signing_repo
set_baseline ""
first=$(git rev-parse HEAD)
fixture_commit "the baseline"
base=$(git rev-parse HEAD)

fixture_commit "unsigned work"
accepted "an empty baseline on both mains lets main through" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $first"
said "... with a warning" "signed-baseline is empty"

must git reset -q --hard "$base"
set_baseline "# the baseline goes here once signing works
"
accepted "a baseline with only a comment counts as empty" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $first"

must git reset -q --hard "$base"
set_baseline "$base
"
refused "when main is new on the remote, the pushed main's baseline applies" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $zero"
said "... so the unsigned commit after it is refused" "needs a good signature"
pushed_main=$(git rev-parse HEAD)
must git switch -q -c elsewhere "$first"
refused "the baseline is read from the main being pushed, not from the checkout" \
  pp "refs/heads/main $pushed_main refs/heads/main $zero"
said "... so the unsigned commit after it is still refused" "needs a good signature"
must git switch -q main
must git reset -q --hard "$base"
set_baseline "$base
" -S
accepted "... and a new main signed after its baseline goes through" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $zero"

must git reset -q --hard "$base"
must git rm -q -- .githooks/signed-baseline
fixture_commit "remove the baseline file"
refused "a main without the baseline file is refused" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $first"
said "... with a hint to restore it" "missing"

must git reset -q --hard "$base"
set_baseline "not-a-commit"
refused "a malformed baseline is refused" pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $first"
said "... and the hook says what it must hold" "one full commit hash"
must git reset -q --hard "$base"
set_baseline "0123456789abcdef0123456789abcdef01234567"
refused "a baseline naming an unknown commit is refused" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $first"
said "... with a hint to fetch it" "not in this repository"
must git reset -q --hard "$base"
set_baseline "$(git rev-parse --short "$base")"
refused "a short hash in the baseline is refused" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $first"
said "... and the hook says what it must hold" "one full commit hash"
must git reset -q --hard "$base"
set_baseline "$base
$first
"
refused "two hashes in the baseline are refused" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $first"
said "... and the hook says what it must hold" "one full commit hash"

must git reset -q --hard "$base"
cr=$(printf '\r')
upper=$(printf '%s' "$base" | tr 'a-f' 'A-F')
set_baseline "  $upper  $cr
" -S
accepted "the baseline may have upper case, spaces and CRLF" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $first"

must git reset -q --hard "$base"
link=$(printf '%s\n' "$base" | git hash-object -w --stdin) &&
  git update-index --cacheinfo "120000,$link,.githooks/signed-baseline" ||
  { echo "setup failed: symlink baseline" >&2; exit 1; }
fixture_commit "the baseline as a symlink" -S
linked=$(git rev-parse HEAD)
refused "a baseline that is a symlink is refused" \
  pp "refs/heads/main $linked refs/heads/main $first"
said "... and the hook says it could not read it" "could not read .githooks/signed-baseline in the main being pushed"
set_baseline ""
refused "a remote main whose baseline can't be read is refused, not taken as empty" \
  pp "refs/heads/main $(git rev-parse HEAD) refs/heads/main $linked"
said "... and the hook says which main" "on the remote's main"

must git reset -q --hard "$base"
set_baseline "$base
# a comment that makes this blob unique
" -S
unread=$(git rev-parse HEAD)
blob=$(git rev-parse "$unread:.githooks/signed-baseline")
rm -f ".git/objects/$(printf '%s' "$blob" | cut -c1-2)/$(printf '%s' "$blob" | cut -c3-)"
if git cat-file -e "$blob" 2>/dev/null; then
  skip "an unreadable baseline: its object could not be removed"
else
  refused "a baseline that can't be read is refused, not taken as empty" \
    pp "refs/heads/main $unread refs/heads/main $first"
  said "... and the hook says so" "could not read .githooks/signed-baseline in the main being pushed"
fi
fi

if want modes; then
echo "file modes in this checkout"
: >"$work/out"
if top=$(git -C "$hooks" rev-parse --show-toplevel 2>/dev/null); then
  for hook in commit-msg pre-commit pre-merge-commit pre-push test.sh; do
    mode=$(git -C "$top" ls-files -s -- ".githooks/$hook" | cut -d ' ' -f 1)
    if [ "$mode" = 100755 ]; then
      ok "$hook is tracked as executable, so git on Linux runs it"
    else
      not_ok "$hook is tracked as executable (mode: ${mode:-not tracked}; stage it with git add --chmod=+x)"
    fi
  done
  # The hooks read these, and refuse every commit and push without them.
  for file in real-history.sh never-commit.awk; do
    if git -C "$top" ls-files --error-unmatch -- ".githooks/$file" >/dev/null 2>&1; then
      ok "$file is tracked, so a fresh clone's hooks can read it"
    else
      not_ok "$file is tracked, so a fresh clone's hooks can read it (stage it with git add)"
    fi
  done
elif [ -e "$hooks/../.git" ]; then
  # in a checkout, a skip would let a missing mode or file pass unseen
  not_ok "file modes: git could not read the checkout this folder is in"
else
  skip "file modes: the hooks folder is not in a git checkout here"
fi
fi

if want pre-push-outgoing; then
echo "pre-push: every outgoing commit"
new_repo
fixture_commit "first"
remote_has HEAD develop
must git switch -q -c feature/notes
stage "private/notes.md"
fixture_commit "add my notes"
refused "an outgoing commit that adds private/ is refused" \
  pp "refs/heads/feature/notes $(git rev-parse HEAD) refs/heads/feature/notes $zero"
said "... and the path is named" "private/notes.md"
refused "a failing tr can't hide it" \
  pp_with "$badtr_path" "$hooks/pre-push" "refs/heads/feature/notes $(git rev-parse HEAD) refs/heads/feature/notes $zero"
said "... and the hook says it could not check" "could not check"
refused "a missing never-commit.awk stops the push" \
  pp_with "$nogl_path" "$work/noawk/pre-push" "refs/heads/feature/notes $(git rev-parse HEAD) refs/heads/feature/notes $zero"
said "... and the hook says it could not check" "could not check"
must git rm -q -- private/notes.md
fixture_commit "remove my notes again"
refused "a private file added and removed again is still refused" \
  pp "refs/heads/feature/notes $(git rev-parse HEAD) refs/heads/feature/notes $zero"

new_repo
fixture_commit "first"
remote_has HEAD develop
stage "private/café.md"
fixture_commit "notes with a non-ASCII name"
refused "an outgoing private path with a non-ASCII name is refused" \
  pp "refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $(git rev-parse HEAD~1)"
said "... and named" "private/caf"

new_repo
stage "private/first-notes.md"
fixture_commit "a first commit that adds private notes"
refused "a first commit (no parent) that adds private/ is refused" \
  pp "refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $zero"

new_repo
fixture_commit "first"
start=$(git rev-parse HEAD)
must git switch -q -c feature/z
stage "docs/z.md"
fixture_commit "feature work"
git switch -q main || { echo "setup failed: switch main" >&2; exit 1; }
git merge -q --no-ff --no-commit feature/z </dev/null >"$work/out" 2>&1 ||
  { echo "setup failed: merge feature/z" >&2; cat "$work/out" >&2; exit 1; }
stage "private/merge-notes.md"
fixture_commit "Merge feature/z"
git rev-parse -q --verify HEAD^2 >/dev/null || { echo "setup failed: no merge commit" >&2; exit 1; }
refused "a private file added in a merge commit itself is refused" \
  pp "refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $start"

new_repo
stage "private/old.md"
fixture_commit "an old mistake the remote already has"
remote_has HEAD develop
printf 'more\n' >>private/old.md && git add -f -- private/old.md ||
  { echo "setup failed: edit private/old.md" >&2; exit 1; }
fixture_commit "edit the old mistake"
refused "an outgoing edit to a private file the remote already has is refused" \
  pp "refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $(git rev-parse HEAD~1)"
said "... and the path is named" "private/old.md"
remote_has HEAD develop
git rm -q -- private/old.md || { echo "setup failed: git rm" >&2; exit 1; }
fixture_commit "remove the old mistake"
accepted "an outgoing commit that only deletes a private file goes through" \
  pp "refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $(git rev-parse HEAD~1)"

new_repo
fixture_commit "first"
remote_has HEAD develop
stage "docs/a.md"
fixture_commit "second"
out="refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $(git rev-parse HEAD~1)"
refused "a commit whose files can't be listed is refused" pp_shim diff-tree "$out"
said "... and the hook says so" "could not list the files in commit"
refused "a commit whose message can't be read is refused" pp_shim log-message "$out"
said "... and the hook says so" "could not read the message of commit"
accepted "... while the same shim, failing nothing, lets the push through" pp_shim none "$out"

new_repo
fixture_commit "first"
remote_has HEAD develop
fixture_commit "Add the hooks" -m "$trailer"
refused "an outgoing commit with AI attribution in its message is refused" \
  pp "refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $(git rev-parse HEAD~1)"
must git config i18n.logOutputEncoding UTF-16
refused "... also when i18n.logOutputEncoding would re-encode the message" \
  pp "refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $(git rev-parse HEAD~1)"
must git config --unset i18n.logOutputEncoding
refused "a ref naming an object that isn't here is refused" \
  pp "refs/heads/develop 2222222222222222222222222222222222222222 refs/heads/develop $zero"
said "... and the hook says why" "not a commit"

new_repo
fixture_commit "first"
remote_has HEAD develop
stage "private/notes.md"
tree=$(git write-tree)
blob=$(git rev-parse :private/notes.md)
git tag -a -m "a tag of a tree" treetag "$tree" || { echo "setup failed: tag" >&2; exit 1; }
git tag -a -m "a release" v1 HEAD || { echo "setup failed: tag" >&2; exit 1; }
refused "a ref that points at a tree is refused" pp "refs/tags/notes $tree refs/tags/notes $zero"
said "... and the hook says why" "not a commit"
refused "a ref that points at a blob is refused" pp "refs/tags/notes $blob refs/tags/notes $zero"
refused "an annotated tag of a tree is refused" \
  pp "refs/tags/treetag $(git rev-parse treetag) refs/tags/treetag $zero"
accepted "an annotated tag of a commit goes through" pp "refs/tags/v1 $(git rev-parse v1) refs/tags/v1 $zero"

# A tag's own message is published with it, and rev-list only sees commits.
git tag -a -m "Release notes

$trailer" attributed HEAD || { echo "setup failed: tag" >&2; exit 1; }
git tag -a -m "Notes, $gen1 $gen2" generated HEAD || { echo "setup failed: tag" >&2; exit 1; }
git tag -a -m "a clean tag of a tag" nested attributed 2>/dev/null ||
  { echo "setup failed: nested tag" >&2; exit 1; }
git tag -a -m "a clean tag of a clean tag" nested-clean v1 2>/dev/null ||
  { echo "setup failed: nested tag" >&2; exit 1; }
refused "an annotated tag with AI attribution in its message is refused" \
  pp "refs/tags/attributed $(git rev-parse attributed) refs/tags/attributed $zero"
said "... and the hook names the tag" "tag $(git rev-parse attributed): its message was refused"
refused "... also with a generated-with line" \
  pp "refs/tags/generated $(git rev-parse generated) refs/tags/generated $zero"
refused "a clean tag of a tag whose message carries attribution is refused" \
  pp "refs/tags/nested $(git rev-parse nested) refs/tags/nested $zero"
said "... and the hook names the inner tag" "tag $(git rev-parse attributed): its message was refused"
accepted "a clean tag of a clean tag goes through" \
  pp "refs/tags/nested-clean $(git rev-parse nested-clean) refs/tags/nested-clean $zero"
tagout="refs/tags/v1 $(git rev-parse v1) refs/tags/v1 $zero"
refused "a tag whose type can't be read is refused" pp_shim cat-file-type "$tagout"
said "... and the hook says so" "could not read the type"
refused "a tag that can't be read is refused" pp_shim cat-file-tag "$tagout"
said "... and the hook says so" "could not read tag"
refused "a tag whose object line isn't a hash is refused" pp_shim tag-object "$tagout"
said "... and the hook says so" "could not read what a tag points at"
accepted "... while the same shim, failing nothing, lets the tag through" pp_shim none "$tagout"

new_repo
fixture_commit "first"
fixture_commit "second"
parent=$(git rev-parse HEAD~1)
rm -f ".git/objects/$(printf '%s' "$parent" | cut -c1-2)/$(printf '%s' "$parent" | cut -c3-)"
if git cat-file -e "$parent" 2>/dev/null; then
  skip "commits that can't be listed: the object could not be removed"
else
  refused "outgoing commits that can't be listed are refused" \
    pp "refs/heads/develop $(git rev-parse HEAD) refs/heads/develop $zero"
  said "... and the hook says so" "could not list"
fi

new_repo
fixture_commit "first"
remote_has HEAD develop
must git switch -q -c feature/x
stage "private/notes.md"
fixture_commit "add my notes"
gone=$(git rev-parse HEAD)
must git update-ref refs/remotes/origin/gone "$gone"
refused "a stale tracking ref doesn't count as published" \
  pp "refs/heads/feature/x $gone refs/heads/feature/x $zero"
said "... so the private file is found" "private/notes.md"
refused "a remote that can't be asked stops the push" \
  pp_to "$work/no-such-remote.git" "refs/heads/feature/x $gone refs/heads/feature/x $zero"
said "... and the hook says so" "could not ask the remote"

new_repo
stage "private/old.md"
fixture_commit "an old mistake the remote already has"
remote_has HEAD develop
stage "docs/new.md"
fixture_commit "new work"
old=$(git rev-parse HEAD~1)
new=$(git rev-parse HEAD)
accepted "commits the remote already has are not checked again" pp "refs/heads/develop $new refs/heads/develop $old"
refused "a failing cut can't hide what the remote has" \
  pp_tool cut "refs/heads/develop $new refs/heads/develop $old"
said "... and the hook says so" "could not read the remote's refs"
refused "nor can a failing sort" pp_tool sort "refs/heads/develop $new refs/heads/develop $old"
said "... and the hook says so" "could not read the remote's refs"
accepted "... while the same shims, failing nothing, let the push through" \
  pp_tool none "refs/heads/develop $new refs/heads/develop $old"
accepted "... also for a new branch on top of them" pp "refs/heads/feature/y $new refs/heads/feature/y $zero"
accepted "... also when the remote's commit isn't known here" \
  pp "refs/heads/develop $new refs/heads/develop 1111111111111111111111111111111111111111"

: >"$STUB_LOG"
: >"$STUB_ENV"
STUB_EXIT=0
accepted "with a clean gitleaks scan, the push goes through" pp_stub "refs/heads/develop $new refs/heads/develop $old"
exactly "gitleaks scans exactly the outgoing commits" \
  "$STUB_LOG" git "--log-opts=$new ^$old" --redact --no-banner --verbose
exactly "... at the top of the repository, with replace objects off" "$STUB_ENV" "prefix=" "no-replace=1"
remote_has "$new" feature/z
: >"$STUB_LOG"
accepted "a new branch is scanned against everything the remote has" \
  pp_stub "refs/heads/feature/y $new refs/heads/feature/y $zero"
exactly "... which is what gitleaks is given" \
  "$STUB_LOG" git "--log-opts=$new ^$(printf '%s\n%s\n' "$new" "$old" | sort | paste -s -d ' ' - | sed 's/ / ^/')" \
  --redact --no-banner --verbose
must mkdir -p sub
: >"$STUB_ENV"
accepted "run from a subfolder, the push goes through" \
  sh -c 'cd sub && printf "%s\n" "$3" | env PATH="$1" sh "$2/pre-push" origin "$4"' \
  sh "$stub_path" "$hooks" "refs/heads/develop $new refs/heads/develop $old" "$remote"
exactly "... and gitleaks still runs at the top" "$STUB_ENV" "prefix=" "no-replace=1"
STUB_EXIT=1
refused "a gitleaks finding stops the push" pp_stub "refs/heads/develop $new refs/heads/develop $old"
STUB_EXIT=2
refused "a gitleaks error stops the push" pp_stub "refs/heads/develop $new refs/heads/develop $old"
STUB_EXIT=0
if [ "$hide_ok" = yes ]; then
  accepted "with gitleaks missing, a clean push goes through" pp "refs/heads/develop $new refs/heads/develop $old"
  said "... with a warning that nothing was scanned" "gitleaks is not installed"
else
  skip "gitleaks missing: it can't be hidden from PATH here"
fi
fi

if want pre-push-release; then
echo "pre-push: the first release"
new_repo
printf '# nightshift\n' >README.md
must git add README.md
fixture_commit "Initial commit"
init=$(git rev-parse HEAD)
remote_has "$init" main
remote_has "$init" develop
must git switch -q -c develop
must mkdir -p .githooks docs
: >.githooks/signed-baseline
printf '# Variable NAMES only\n' >.env.example
printf 'plan\n' >docs/PLAN.md
must git add .githooks .env.example docs
fixture_commit "Add the scaffold"
must git switch -q main
git merge -q --no-ff -m "Merge branch 'develop'" develop </dev/null ||
  { echo "setup failed: release merge" >&2; exit 1; }
accepted "scaffold on develop, unsigned merge to main, empty baseline: the push goes through" \
  pp "refs/heads/main $(git rev-parse main) refs/heads/main $init" \
  "refs/heads/develop $(git rev-parse develop) refs/heads/develop $init"
said "... with a warning that the baseline is empty" "signed-baseline is empty"
if [ "$hide_ok" = yes ]; then
  said "... and one that gitleaks is missing" "gitleaks is not installed"
fi
fi

echo
echo "$passed passed, $failed failed, $skipped skipped"
if [ $((passed + failed)) -eq 0 ]; then
  echo "no tests ran: check the section names" >&2
  exit 1
fi
[ "$failed" -eq 0 ]
