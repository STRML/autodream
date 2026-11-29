#!/bin/bash

_autodream_lib_config_dir() {
  local self f
  self="${BASH_SOURCE[0]}"
  if [ -L "$self" ]; then
    f=$(readlink "$self")
    case "$f" in /*) self="$f" ;; *) self="$(dirname "$self")/$f" ;; esac
  fi
  cd -P "$(dirname "$self")" 2>/dev/null && pwd
}

_autodream_config_helper() {
  local d f
  d=$(_autodream_lib_config_dir)
  for f in "$d/migrate-config.py" "${AUTODREAM_DIR:-$HOME/.claude/autodream}/migrate-config.py"; do
    if [ -r "$f" ]; then printf '%s' "$f"; return 0; fi
  done
  return 1
}

_autodream_config_base() {
  local d f
  d=$(_autodream_lib_config_dir)
  for f in "$d/../example/config.example" "$d/config.example" "${AUTODREAM_DIR:-$HOME/.claude/autodream}/config.example"; do
    if [ -r "$f" ]; then printf '%s' "$f"; return 0; fi
  done
  return 1
}

resolve_autodream_config() {
  local dir="${1:-${AUTODREAM_DIR:-$HOME/.claude/autodream}}"
  local dry="${2:-0}"
  if [ -n "${AUTODREAM_CONFIG:-}" ]; then
    printf '%s\n' "$AUTODREAM_CONFIG"
    return 0
  fi
  local norm_dir legacy_dir target legacy helper base
  norm_dir=$(printf '%s' "$dir" | sed 's:/*$::')
  legacy_dir=$(printf '%s' "$HOME/.claude/autodream" | sed 's:/*$::')
  if [ "$norm_dir" != "$legacy_dir" ]; then
    printf '%s\n' "$norm_dir/config"
    return 0
  fi
  target="$HOME/.autodream/config"
  legacy="$legacy_dir/config"
  if [ -f "$legacy" ]; then
    if [ "$dry" = "1" ]; then
      printf '  [dry-run] migrate config %s -> %s (3-way merge, delete old)\n' "$legacy" "$target" >&2
    else
      helper=$(_autodream_config_helper 2>/dev/null) || helper=""
      base=$(_autodream_config_base 2>/dev/null) || base=""
      if [ -n "$helper" ] && command -v python3 >/dev/null 2>&1; then
        if [ -n "$base" ]; then
          python3 -I "$helper" "$legacy" "$target" "$base" || {
            printf '%s\n' "$legacy"
            return 0
          }
        else
          python3 -I "$helper" "$legacy" "$target" || {
            printf '%s\n' "$legacy"
            return 0
          }
        fi
      else
        printf '%s\n' "$legacy"
        return 0
      fi
    fi
  fi
  printf '%s\n' "$target"
}
