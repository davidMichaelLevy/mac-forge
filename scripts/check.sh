#!/usr/bin/env bash
# Syntax-check and shellcheck every bash script in this repo.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0

scripts=(
  "$ROOT/bootstrap.sh"
  "$ROOT/forge.sh"
  "$ROOT/install.sh"
  "$ROOT/lib/common.sh"
  "$ROOT/lib/sync.sh"
  "$ROOT/lib/preinstalled.sh"
  "$ROOT/scripts/check.sh"
  "$ROOT/libexec/brew-update-check"
)

for f in "$ROOT/modules/"*.sh; do
  [ -f "$f" ] && scripts+=("$f")
done

echo "==> bash -n"
for f in "${scripts[@]}"; do
  if ! bash -n "$f"; then
    echo "syntax error: $f" >&2
    fail=1
  else
    echo "    ok  ${f#"$ROOT/"}"
  fi
done

for cfg in config.defaults.sh config.example.sh; do
  if ! bash -n "$ROOT/config/$cfg"; then
    echo "syntax error: config/$cfg" >&2
    fail=1
  else
    echo "    ok  config/$cfg"
  fi
done

if command -v shellcheck >/dev/null 2>&1; then
  echo "==> shellcheck"
  if ! (cd "$ROOT" && shellcheck --source-path="$ROOT" \
    "$ROOT/bootstrap.sh" \
    "$ROOT/forge.sh" \
    "$ROOT/install.sh" \
    "$ROOT/lib/common.sh" \
    "$ROOT/lib/sync.sh" \
    "$ROOT/lib/preinstalled.sh" \
    "$ROOT/scripts/check.sh" \
    "$ROOT/modules/"*.sh \
    "$ROOT/config/config.defaults.sh" \
    "$ROOT/config/config.example.sh"); then
    fail=1
  fi
else
  echo "shellcheck is not installed; install it with: brew install shellcheck" >&2
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "check failed" >&2
  exit 1
fi

echo "all checks passed"
