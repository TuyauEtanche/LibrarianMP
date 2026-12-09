#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

echo "=== LIBRARIANMP TASK REPORT ==="
echo "Branch: $(git branch --show-current)"
echo "Latest commit: $(git log -1 --format='%h %s')"

mapfile -d '' -t changed < <(
  {
    git diff --name-only -z HEAD
    git ls-files --others --exclude-standard -z
  } | sort -zu
)

echo
echo "=== WORKING TREE ==="
if ((${#changed[@]} == 0)); then
  echo "Clean"
else
  printf '%s\n' "${changed[@]}"
  echo
  git diff --stat HEAD
fi

echo
echo "=== AFFECTED AREAS ==="
areas=()
for file in "${changed[@]}"; do
  case "$file" in
    bridge/*) areas+=("Bridge") ;;
    relay/*) areas+=("Relay") ;;
    mod/LibrarianMP/Scripts/*) areas+=("Lua mod") ;;
    test/*) areas+=("Tests") ;;
    ui/*) areas+=("UI") ;;
    scripts/*|third_party/*) areas+=("Build/test tooling") ;;
    docs/*|*.md|.claude/*) areas+=("Documentation/instructions") ;;
    *) areas+=("Other") ;;
  esac
done

if ((${#areas[@]})); then
  printf '%s\n' "${areas[@]}" | sort -u
else
  echo "No outstanding changes"
fi

echo
echo "=== VERSION CONSISTENCY ==="
mod_version=$(sed -n 's/^local VERSION = "\(.*\)"/\1/p' mod/LibrarianMP/Scripts/main.lua | head -1)
mod_net=$(sed -n 's/^local NET_VERSION = "\(.*\)"/\1/p' mod/LibrarianMP/Scripts/main.lua | head -1)
bridge_net=$(sed -nE 's/^[[:space:]]*NetVersion[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' bridge/main.go | head -1)
changelog_version=$(sed -nE 's/^## ([0-9][^ ]*).*/\1/p' CHANGELOG.md | head -1)

printf 'Mod version:       %s\n' "${mod_version:-MISSING}"
printf 'Latest changelog:  %s\n' "${changelog_version:-MISSING}"
printf 'Lua bridge version: %s\n' "${mod_net:-MISSING}"
printf 'Go bridge version:  %s\n' "${bridge_net:-MISSING}"

if [[ -n "$mod_version" && "$mod_version" == "$changelog_version" ]]; then
  echo "Mod/changelog consistency: PASS"
else
  echo "Mod/changelog consistency: WARNING"
fi

if [[ -n "$mod_net" && "$mod_net" == "$bridge_net" ]]; then
  echo "Bridge version consistency: PASS"
else
  echo "Bridge version consistency: WARNING"
fi

echo
echo "=== WHITESPACE CHECK ==="
if git diff --check HEAD; then
  echo "PASS"
else
  echo "WARNING: whitespace problems detected"
fi

echo
echo "Report complete."
