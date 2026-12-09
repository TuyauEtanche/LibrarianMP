#!/usr/bin/env bash
# Runs only the checks the working-tree changes need (the lmp-test skill lists them).
# Needs Bash 4.4 or later (mapfile -d ''): Linux, WSL, Git Bash and CI have it. macOS is not
# supported (its /bin/bash is 3.2); a newer bash from Homebrew would work but is untested.
set -euo pipefail

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  echo "test-changed.sh needs Bash 4.4 or later (this is $BASH_VERSION)." >&2
  exit 1
fi

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
SCRIPTS="$ROOT/mod/LibrarianMP/Scripts"

mapfile -d '' -t changed < <(
  {
    git diff --name-only -z HEAD
    git ls-files --others --exclude-standard -z
  } | sort -zu
)

if ((${#changed[@]} == 0)); then
  echo "No changes detected; skipping tests."
  exit 0
fi

bridge=0
relay=0
lua=0
full=0
meaningful=0

for file in "${changed[@]}"; do
  case "$file" in
    .claude/*|docs/*|*.md)
      ;;
    bridge/*)
      bridge=1
      meaningful=1
      ;;
    relay/*)
      relay=1
      meaningful=1
      ;;
    mod/LibrarianMP/Scripts/*.lua)
      lua=1
      meaningful=1
      ;;
    test/*.lua)
      meaningful=1
      if [[ "$file" == "test/harness.lua" ]]; then
        full=1
      else
        lua=1
      fi
      ;;
    scripts/efficiency-*.py|scripts/change-report.sh)
      # Local reporting utilities do not affect the game or test suite.
      ;;
    scripts/test.sh)
      # Header/comment-only edits do not change test behavior.
      if git diff --unified=0 HEAD -- "$file" |
        awk '/^[+-]/ && substr($0,1,3)!="+++" && substr($0,1,3)!="---" {
          line = substr($0, 2)
          if (line !~ /^[[:space:]]*(#|$)/) bad = 1
        } END { exit bad }'; then
        :
      else
        full=1
        meaningful=1
      fi
      ;;
    scripts/*|third_party/*|test/*)
      full=1
      meaningful=1
      ;;
    *)
      full=1
      meaningful=1
      ;;
  esac
done

if ((meaningful == 0)); then
  echo "Documentation-only changes; skipping tests."
  exit 0
fi

LOG=$(mktemp /tmp/lmp-tests.XXXXXX.log)

show_failure() {
  local label=$1
  local status=$2
  echo
  echo "FAILED: $label (exit $status)"
  echo "Last 60 log lines:"
  tail -60 "$LOG"
  echo
  echo "Full log: $LOG"
  exit "$status"
}

run_logged() {
  local label=$1
  shift

  if "$@" >>"$LOG" 2>&1; then
    echo "PASS: $label"
  else
    local status=$?
    show_failure "$label" "$status"
  fi
}

run_isolated() {
  local test_file=$1
  local tmp status

  tmp=$(mktemp -d)
  if (cd "$tmp" && lua5.4 "$ROOT/$test_file" "$SCRIPTS") >>"$LOG" 2>&1; then
    rm -rf "$tmp"
    echo "PASS: $test_file"
  else
    status=$?
    rm -rf "$tmp"
    show_failure "$test_file" "$status"
  fi
}

if ((full)); then
  echo "Full-suite changes detected."
  run_logged "Full regression suite" bash scripts/test.sh
else
  if ((bridge)); then
    run_logged "Bridge Go tests" bash -c 'cd bridge && go test ./...'
  fi

  if ((relay)); then
    run_logged "Relay vet and Go tests" bash -c \
      'cd relay && go vet ./... && go test -count=1 ./...'
  fi

  if ((lua)); then
    command -v lua5.4 >/dev/null || {
      echo "lua5.4 not found. Run .claude/skills/lmp-test/scripts/build-lua.sh" >&2
      exit 1
    }

    # Syntax check with lua5.4 itself: the one build-lua.sh makes has no luac.
    SYNTAX_CHECK=$(mktemp /tmp/lmp-syntax.XXXXXX.lua)
    trap 'rm -f "$SYNTAX_CHECK"' EXIT
    echo 'local f, err = loadfile(arg[1]) if not f then io.stderr:write(err, "\n") os.exit(1) end' \
      >"$SYNTAX_CHECK"

    for file in "${changed[@]}"; do
      if [[ "$file" == *.lua && -f "$file" ]]; then
        run_logged "Lua syntax: $file" lua5.4 "$SYNTAX_CHECK" "$file"
      fi
    done

    run_logged "Lua save-sync tests" lua5.4 test/savesync_test.lua "$SCRIPTS"
    run_isolated test/config_test.lua
    run_isolated test/perf_test.lua
    run_isolated test/fallback_update_test.lua
  fi

  for file in "${changed[@]}"; do
    if [[ "$file" == *.json && -f "$file" ]]; then
      run_logged "JSON syntax: $file" python3 -m json.tool "$file"
    fi
  done
fi

echo
# A successful manual or automatic run clears previously cached failures.
rm -f /tmp/lmp-claude-test-failed-*.sha256

echo "=== TEST SUMMARY ==="
grep -E '^(ok[[:space:]]|savesync: OK|config migration: OK|perf: all checks passed|fallback updater: OK|game simulation .*: OK)' \
  "$LOG" | tail -20 || true
echo
echo "All applicable tests passed."
echo "Full log: $LOG"
