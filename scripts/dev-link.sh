#!/usr/bin/env bash
#
# dev-link.sh — point a built hyprwhspr-nix package at a local upstream
# clone for in-place development.
#
# Validates that the given directory looks like a hyprwhspr source tree,
# then prints an `export HYPRWHSPR_DEV_ROOT=...` line on stdout. The
# launcher in this flake honors that env var and reads source from the
# given path instead of the read-only /nix/store copy.
#
# The flake's locked dependency closure (the venv) is still used —
# this only swaps Python source files, so it's perfect for iterating
# on upstream code without rebuilding the flake. If upstream gains a
# new dependency, you'll need to bump pyproject.toml and re-lock.
#
# Usage:
#   eval "$(./scripts/dev-link.sh ~/code/hyprwhspr-upstream)"
#   ./result/bin/hyprwhspr status
#
# Or copy the printed line into your shell rc file for persistence.
#
# To unlink: `unset HYPRWHSPR_DEV_ROOT`.

set -euo pipefail

log() { printf '%s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }

if [[ $# -ne 1 ]]; then
  log "usage: $0 <path-to-upstream-clone>"
  exit 2
fi

target="$1"

[[ -d "$target" ]] || die "not a directory: $target"

abs_target="$(cd "$target" && pwd)"

[[ -f "$abs_target/lib/cli.py" ]] || die "not a hyprwhspr source tree (missing lib/cli.py): $abs_target"
[[ -f "$abs_target/lib/main.py" ]] || die "not a hyprwhspr source tree (missing lib/main.py): $abs_target"

log "ok: $abs_target looks like a hyprwhspr source tree"
log ""
log "to activate in the current shell:"
log "  eval \"\$($0 $target)\""
log ""
log "to deactivate:"
log "  unset HYPRWHSPR_DEV_ROOT"
log ""

printf 'export HYPRWHSPR_DEV_ROOT=%q\n' "$abs_target"
