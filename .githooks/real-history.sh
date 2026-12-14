# real-history.sh: sourced by pre-commit and pre-push, after they cd to the top
# of the working tree.
#
# git can be set up to show a different history from the one it writes:
#   - a replace ref swaps one object for another whenever git reads it, but a
#     commit or a push writes the real one;
#   - a graft file gives a commit different parents, which can hide a commit
#     from the range the hooks check.
# GIT_NO_REPLACE_OBJECTS turns replacing off for every git command the hook runs,
# gitleaks' own included. real_history then refuses a repository that has replace
# refs or grafts at all, so nothing relies on that alone.

GIT_NO_REPLACE_OBJECTS=1
export GIT_NO_REPLACE_OBJECTS

# real_history <hook name>: prints why and returns 1 when this repository can
# show the hooks a different history from the one git writes.
real_history() {
  if [ -n "${GIT_REPLACE_REF_BASE+set}" ]; then
    echo "$1: GIT_REPLACE_REF_BASE is set, which moves git's replace refs. Unset it and try again." >&2
    return 1
  fi
  if [ -n "${GIT_GRAFT_FILE+set}" ]; then
    echo "$1: GIT_GRAFT_FILE is set, which can give commits different parents. Unset it and try again." >&2
    return 1
  fi
  if ! replaced=$(git for-each-ref --count=1 --format='%(refname)' refs/replace/); then
    echo "$1: could not list refs/replace/." >&2
    return 1
  fi
  if [ -n "$replaced" ]; then
    echo "$1: this repository has replace refs under refs/replace/, which can make git show the hooks a different object from the one it writes. List them with 'git replace -l' and remove each with 'git replace -d <object>'." >&2
    return 1
  fi
  if ! grafts=$(git rev-parse --git-path info/grafts); then
    echo "$1: could not find the repository's graft file." >&2
    return 1
  fi
  if [ -e "$grafts" ]; then
    echo "$1: this repository has a graft file ($grafts), which can give commits different parents and hide one from the checks. Remove it." >&2
    return 1
  fi
  return 0
}
