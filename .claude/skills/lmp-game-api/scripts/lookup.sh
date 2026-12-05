#!/usr/bin/env bash
# Look things up in docs/game-classes.txt (113 KB: never read it whole).
#
#   lookup.sh <pattern>            matching props/funcs, each with its class and owning section
#   lookup.sh --class <Name>       one class's own section (not its inherited parents)
#   lookup.sh --list               the classes in the dump
# Patterns are case-insensitive extended regexes, e.g. 'InsertBook|BookDetached'.
set -euo pipefail
F="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)/docs/game-classes.txt"
case "${1:-}" in
  ""|-h|--help) sed -n '2,8p' "$0"; exit 0 ;;
  --list) grep '^## ' "$F" | grep -v '^## sample' | sed 's/^## //'; exit 0 ;;
  --class)
    awk -v c="$2" '
      /^## /{inc = (tolower($2) == tolower(c)); own = 0; if (inc) print; next}
      inc && /^  \[/{own = (tolower($0) ~ "\\[" tolower(c) "\\]"); if (own) print; next}
      inc && own' "$F"; exit 0 ;;
esac
awk -v p="$1" '
  /^## /{cls = $2; next}
  /^  \[/{sec = $1; next}
  tolower($0) ~ tolower(p) && /^    (prop|func) /{sub(/^ +/, ""); print cls " " sec "  " $0}' "$F" | sort -u | head -60
