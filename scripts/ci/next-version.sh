#!/usr/bin/env bash
# Decide the next release from Conventional Commits since the last vX.Y.Z tag.
#
#   scripts/ci/next-version.sh [notes-file]
#
# Prints `release=true|false`, `version=X.Y.Z`, `previous=vA.B.C|` (GITHUB_OUTPUT format)
# and, if notes-file is given, writes Markdown release notes grouped by type.
#
# Bump rules (pre-1.0, breaking changes bump the minor, as SemVer suggests for 0.y.z):
#   feat!/BREAKING CHANGE -> major (minor while 0.x)   feat -> minor   fix/perf -> patch
#   anything else (docs, ci, chore, refactor, test, build, style) -> no release
# No tag yet -> the first release is 0.1.0.
set -euo pipefail

notes="${1:-}"
TYPES='feat|fix|perf|refactor|docs|test|build|ci|chore|style|revert'
HEAD_RE="^(${TYPES})(\\(([^)]*)\\))?(!)?: (.+)\$"

prev="$(git describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null || true)"
if [[ -n "$prev" ]]; then
  range="${prev}..HEAD"
  IFS=. read -r major minor patch <<<"${prev#v}"
  patch="${patch%%-*}"
else
  range="HEAD"
fi

bump=0 # 0 none, 1 patch, 2 minor, 3 major
breaking=() feats=() fixes=() perfs=()
while IFS=$'\x1f' read -r -d $'\x1e' sha subject body; do
  sha="${sha//$'\n'/}"
  [[ "$subject" =~ $HEAD_RE ]] || continue
  type="${BASH_REMATCH[1]}" scope="${BASH_REMATCH[3]}" bang="${BASH_REMATCH[4]}" desc="${BASH_REMATCH[5]}"
  line="- ${scope:+**${scope}:** }${desc} (${sha:0:7})"
  if [[ -n "$bang" || "$body" == *"BREAKING CHANGE:"* || "$body" == *"BREAKING-CHANGE:"* ]]; then
    breaking+=("$line"); (( bump < 3 )) && bump=3
  fi
  case "$type" in
    feat) feats+=("$line"); (( bump < 2 )) && bump=2 ;;
    fix)  fixes+=("$line"); (( bump < 1 )) && bump=1 ;;
    perf) perfs+=("$line"); (( bump < 1 )) && bump=1 ;;
  esac
done < <(git log --no-merges --format='%H%x1f%s%x1f%b%x1e' "$range")

if [[ -z "$prev" ]]; then
  version="0.1.0"; release=true
elif (( bump == 0 )); then
  version="${prev#v}"; release=false
else
  if (( bump == 3 && major == 0 )); then bump=2; fi
  case "$bump" in
    3) version="$((major + 1)).0.0" ;;
    2) version="${major}.$((minor + 1)).0" ;;
    1) version="${major}.${minor}.$((patch + 1))" ;;
  esac
  release=true
fi

echo "release=$release"
echo "version=$version"
echo "previous=$prev"

[[ -n "$notes" && "$release" == true ]] || exit 0
{
  section() { # title, items...
    local title="$1"; shift
    (( $# )) || return 0
    printf '### %s\n\n' "$title"; printf '%s\n' "$@"; printf '\n'
  }
  if [[ -z "$prev" ]]; then
    printf 'First release of tex.\n\n'
  fi
  section "⚠️ Breaking changes" ${breaking[@]+"${breaking[@]}"}
  section "Features" ${feats[@]+"${feats[@]}"}
  section "Fixes" ${fixes[@]+"${fixes[@]}"}
  section "Performance" ${perfs[@]+"${perfs[@]}"}
} > "$notes"
