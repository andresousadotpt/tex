#!/usr/bin/env bash
# Check commit messages / PR titles against Conventional Commits 1.0.0.
# Releases are derived from these messages, so the format is enforced.
#
#   scripts/ci/check-commits.sh --message-file .git/COMMIT_EDITMSG   # commit-msg hook
#   scripts/ci/check-commits.sh --title "feat(app): add menu bar"    # PR title
#   scripts/ci/check-commits.sh --range BASE..HEAD                   # pushed commits
#
# Format:  <type>[(scope)][!]: <description>
#   types:  feat fix perf refactor docs test build ci chore style revert
#   scope:  lowercase, e.g. daemon cli app protocol ci docs design deps release
#   header: at most 100 characters, description starts lowercase-or-digit, no trailing period
set -euo pipefail

TYPES='feat|fix|perf|refactor|docs|test|build|ci|chore|style|revert'
RE="^(${TYPES})(\\([a-z0-9][a-z0-9._/-]*(,[a-z0-9][a-z0-9._/-]*)*\\))?!?: [^ A-Z].*[^.]\$|^(${TYPES})(\\([a-z0-9][a-z0-9._/-]*(,[a-z0-9][a-z0-9._/-]*)*\\))?!?: [^ A-Z]\$"
MAX=100

fail=0
check() { # $1 header, $2 label
  local h="$1" label="$2"
  # Messages git or GitHub generate themselves.
  if [[ "$h" =~ ^(Merge\ |Revert\ \"|fixup!\ |squash!\ |amend!\ ) ]]; then
    return 0
  fi
  if [[ ! "$h" =~ $RE ]]; then
    echo "✗ $label: \"$h\"" >&2
    echo "  expected: <type>(<scope>): <description>   types: ${TYPES//|/ }" >&2
    echo "  e.g.      feat(app): add menu bar status item" >&2
    fail=1
  elif (( ${#h} > MAX )); then
    echo "✗ $label: header is ${#h} chars (max $MAX): \"$h\"" >&2
    fail=1
  else
    echo "✓ $label: $h"
  fi
}

case "${1:-}" in
  --message-file)
    # First non-comment, non-empty line.
    header="$(grep -v '^#' "$2" | sed '/^[[:space:]]*$/d' | head -n1)"
    check "$header" "commit message"
    ;;
  --title)
    check "$2" "PR title"
    ;;
  --range)
    while IFS=$'\t' read -r sha header; do
      check "$header" "commit ${sha:0:12}"
    done < <(git log --no-merges --format='%H%x09%s' "$2")
    ;;
  *)
    echo "usage: $0 --message-file FILE | --title TITLE | --range A..B" >&2
    exit 2
    ;;
esac

if (( fail )); then
  echo "See CONTRIBUTING.md#commit-messages" >&2
  exit 1
fi
