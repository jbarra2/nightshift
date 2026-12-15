# Git hooks

Turn them on once per clone: `git config core.hooksPath .githooks`

- `commit-msg` refuses AI attribution in a commit message.
- `pre-commit` refuses staged paths that must never be committed (the rules are in `never-commit.awk`), then scans the staged changes with gitleaks. `pre-merge-commit` runs it before `git merge` records a merge.
- `pre-push` runs the same path and message checks on every outgoing commit, on any branch, and scans those commits with gitleaks. A pushed annotated tag's message, and those of the tags it points at, get the message check too. Outgoing means not reachable from anything the remote has, asked with `git ls-remote` at push time; a ref that isn't a commit, or a tag of one, is refused. A push to `main` also needs a good signature on every first-parent commit after the commit named in `signed-baseline`. That file is read from `main`, never the working tree: from the remote's `main` once it holds a baseline, otherwise from the `main` being pushed. While it is empty, as it was before signing was set up, that check only warns.
- `real-history.sh` makes both hooks, and gitleaks, read the objects git really commits and pushes (`GIT_NO_REPLACE_OBJECTS=1`), and refuses a repository with replace refs or grafts. `pre-push` also refuses a shallow clone, reads messages as UTF-8, and pins the programs that verify signatures.
- Without gitleaks installed, both scans print a warning instead of running.
- `sh .githooks/test.sh` tests all of them in throwaway repositories, each with a throwaway bare repository as its remote, and checks that the hooks are tracked as executable.
