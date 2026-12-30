#!/usr/bin/env bash
# Idempotent symlink and template-if-missing link engine.
# Requires lib/common.sh to be sourced first.

LINK_CREATED=0
LINK_BACKED_UP=0
LINK_UNCHANGED=0
LINK_SKIPPED=0
LINK_WOULD_CHANGE=0

expand_link_dest() {
  local raw="$1"
  case "$raw" in
    \~/*)
      printf '%s/%s\n' "$HOME" "${raw#\~/}"
      ;;
    \~)
      printf '%s\n' "$HOME"
      ;;
    *)
      printf '%s\n' "$raw"
      ;;
  esac
}

next_backup_path() {
  local dest="$1"
  local ts
  ts="$(date +%Y%m%d%H%M%S)"
  local candidate="${dest}.bak.${ts}"
  local n=1
  while [ -e "$candidate" ] || [ -L "$candidate" ]; do
    candidate="${dest}.bak.${ts}.${n}"
    n=$((n + 1))
  done
  printf '%s\n' "$candidate"
}

apply_single_link() {
  local repo_root="$1"
  local id="$2"
  local src_rel="$3"
  local dest_raw="$4"
  local mode="$5"
  local gui="$6"

  if [ "$gui" = "true" ] && [ "${NO_GUI:-0}" -eq 1 ]; then
    log_info "link[$id]: skipped (--no-gui)"
    LINK_SKIPPED=$((LINK_SKIPPED + 1))
    return 0
  fi

  local src_abs="$repo_root/$src_rel"
  if [ ! -e "$src_abs" ]; then
    log_err "link[$id]: missing source $src_abs"
    return 1
  fi

  local dest
  dest="$(expand_link_dest "$dest_raw")"
  local dest_dir
  dest_dir="$(dirname "$dest")"

  case "$mode" in
    symlink)
      if [ -L "$dest" ]; then
        local current_target
        current_target="$(readlink "$dest")"
        if [ "$current_target" = "$src_abs" ]; then
          log_info "link[$id]: unchanged ($dest)"
          LINK_UNCHANGED=$((LINK_UNCHANGED + 1))
          return 0
        fi
      fi

      if [ -e "$dest" ] || [ -L "$dest" ]; then
        local backup_path
        backup_path="$(next_backup_path "$dest")"
        if [ "${DRY_RUN:-0}" -eq 1 ]; then
          printf '[dry-run] backup %s -> %s\n' "$dest" "$backup_path"
          printf '[dry-run] ln -s %s %s\n' "$src_abs" "$dest"
          LINK_WOULD_CHANGE=$((LINK_WOULD_CHANGE + 1))
          return 0
        fi
        mv "$dest" "$backup_path"
        log_info "link[$id]: backed up existing file to $backup_path"
        LINK_BACKED_UP=$((LINK_BACKED_UP + 1))
      elif [ "${DRY_RUN:-0}" -eq 1 ]; then
        printf '[dry-run] mkdir -p %s && ln -s %s %s\n' "$dest_dir" "$src_abs" "$dest"
        LINK_WOULD_CHANGE=$((LINK_WOULD_CHANGE + 1))
        return 0
      fi

      mkdir -p "$dest_dir"
      ln -s "$src_abs" "$dest"
      log_info "link[$id]: linked $dest -> $src_abs"
      LINK_CREATED=$((LINK_CREATED + 1))
      ;;

    template-if-missing)
      if [ -e "$dest" ] || [ -L "$dest" ]; then
        log_info "link[$id]: preserved existing $dest"
        LINK_UNCHANGED=$((LINK_UNCHANGED + 1))
        return 0
      fi

      if [ "${DRY_RUN:-0}" -eq 1 ]; then
        printf '[dry-run] mkdir -p %s && cp %s %s\n' "$dest_dir" "$src_abs" "$dest"
        LINK_WOULD_CHANGE=$((LINK_WOULD_CHANGE + 1))
        return 0
      fi

      mkdir -p "$dest_dir"
      cp "$src_abs" "$dest"
      log_info "link[$id]: created from template $dest"
      LINK_CREATED=$((LINK_CREATED + 1))
      ;;

    *)
      log_err "link[$id]: unsupported mode '$mode'"
      return 1
      ;;
  esac
}

apply_declarative_links() {
  local repo_root="$1"
  local target_os="$2"
  local links_file="$repo_root/manifest/links.json"

  LINK_CREATED=0
  LINK_BACKED_UP=0
  LINK_UNCHANGED=0
  LINK_SKIPPED=0
  LINK_WOULD_CHANGE=0

  local rows
  rows="$(manifest_query_links "$links_file" "$target_os")"

  local id src_rel dest_raw mode gui
  while IFS=$'\t' read -r id src_rel dest_raw mode gui; do
    [ -z "$id" ] && continue
    apply_single_link "$repo_root" "$id" "$src_rel" "$dest_raw" "$mode" "$gui"
  done <<< "$rows"

  log_info "links summary: created=$LINK_CREATED backed_up=$LINK_BACKED_UP unchanged=$LINK_UNCHANGED skipped=$LINK_SKIPPED dry_run_planned=$LINK_WOULD_CHANGE"
}
