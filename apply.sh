#!/usr/bin/env bash
# apply.sh — deploy the managed plain files of a content directory into a
# target root (default: $HOME). One direction of the round trip; the other
# is sync.sh. Both use exactly the same managed file set.
#
# Files are COPIED (mode and timestamps preserved), never symlinked — some
# programs save settings by renaming a temp file onto the config path, which
# replaces any symlink a farm planted there (an in-place write would merely
# follow it). A target file that differs is first backed up under
#   <root>/.local/state/homefiles/backup/<run>/<original path>
# (one fresh directory per run, so same-second runs never overwrite older
# backups). Idempotent: re-running after a content change deploys only the
# difference. --dry-run writes nothing — not even backup directories.
#
#   apply.sh                                use <script dir>/home as content
#   apply.sh --content ~/myconfig           your own content directory
#   apply.sh --root /tmp/fakehome --dry-run preview against a sandbox
#
# Rules for what is managed, and for symlinks, escapes and failures, are
# described in README.md. Nothing is ever deleted on the target.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$here/lib/common.sh"

APP=homefiles
DRY_RUN=0
CONTENT_DIR=""
TARGET_ROOT=""

usage() { sed -n '2,20p' "$0"; exit "${1:-0}"; }
while [ $# -gt 0 ]; do
    case $1 in
        --dry-run) DRY_RUN=1 ;;
        --content) CONTENT_DIR=$2; shift ;;
        --root)    TARGET_ROOT=$2; shift ;;
        -h|--help) usage 0 ;;
        *)         usage 2 1>&2 ;;
    esac
    shift
done
export DRY_RUN

: "${CONTENT_DIR:=$here/home}"
[ -d "$CONTENT_DIR" ] || die "content directory not found: $CONTENT_DIR (pass --content DIR)"
: "${TARGET_ROOT:=$HOME}"
[ -d "$TARGET_ROOT" ] || die "target root not found: $TARGET_ROOT"
case "$(real_path "$CONTENT_DIR")" in "$(real_path "$TARGET_ROOT")"*) die "content and root must be disjoint trees" ;; esac

STATE_BASE=$TARGET_ROOT/.local/state/$APP/backup
backup_dir=""
installed=0 updated=0 errors=0

# One backup directory per run, created lazily on the first overwrite.
new_backup_run() {
    [ -n "$backup_dir" ] && { printf '%s' "$backup_dir"; return 0; }
    local ts cand n=0
    ts=$(date +%Y%m%d-%H%M%S)
    cand=$STATE_BASE/$ts
    while [ -e "$cand" ]; do n=$((n+1)); cand=$STATE_BASE/$ts-$n; done
    run mkdir -p -- "$STATE_BASE" || return 1
    run mkdir -- "$cand" || return 1
    backup_dir=$cand
    printf '%s' "$cand"
}

backup_target() {  # backup_target REL PATH — save the existing target as-is
    local rel=$1 dest=$2 dir
    dir=$(new_backup_run) || { warn "cannot create backup directory; skipping ~/$rel"; errors=$((errors+1)); return 1; }
    run mkdir -p -- "$dir/$(dirname "$rel")"
    run cp -a -- "$dest" "$dir/$rel" || { warn "backup of ~/$rel failed; skipping"; errors=$((errors+1)); return 1; }
}

apply_file() {  # content → target
    local rel=$1 src dest parent target
    src=$CONTENT_DIR/$rel
    dest=$TARGET_ROOT/$rel
    if [ ! -e "$src" ] && [ ! -L "$src" ]; then
        warn "tracked in content but missing from the worktree: $rel (deploy others' config first?)"
        errors=$((errors+1)); return 0
    fi
    if [ -L "$src" ]; then
        target=$(readlink "$src")
        if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$target" ]; then return 0; fi
        if [ -e "$dest" ] && [ ! -L "$dest" ] && [ -d "$dest" ]; then
            warn "target is a real directory, content has a symlink: ~/$rel (resolve by hand)"
            errors=$((errors+1)); return 0
        fi
        parent=$(ensure_parent "$TARGET_ROOT" "$rel") \
            || { warn "escape guard refused ~/$rel"; errors=$((errors+1)); return 0; }
        if [ -e "$dest" ] || [ -L "$dest" ]; then
            if ! backup_target "$rel" "$dest"; then return 0; fi
            info "update  ~/$rel (existing saved to backup)"
            run rm -f -- "$dest"
            updated=$((updated+1))
        else
            info "install ~/$rel"
            installed=$((installed+1))
        fi
        run ln -sfn -- "$target" "$dest"
    elif [ -f "$src" ]; then
        if [ -f "$dest" ] && [ ! -L "$dest" ] && cmp -s -- "$src" "$dest"; then return 0; fi
        if [ -e "$dest" ] && [ ! -L "$dest" ] && [ -d "$dest" ]; then
            warn "target is a real directory, content has a file: ~/$rel (resolve by hand)"
            errors=$((errors+1)); return 0
        fi
        parent=$(ensure_parent "$TARGET_ROOT" "$rel") \
            || { warn "escape guard refused ~/$rel"; errors=$((errors+1)); return 0; }
        if [ -e "$dest" ] || [ -L "$dest" ]; then
            if ! backup_target "$rel" "$dest"; then return 0; fi
            info "update  ~/$rel (existing saved to backup)"
            run rm -f -- "$dest"
            updated=$((updated+1))
        else
            info "install ~/$rel"
            installed=$((installed+1))
        fi
        run cp -p -- "$src" "$dest"
    else
        warn "unsupported type in content (not a file or symlink): $rel"
        errors=$((errors+1))
    fi
}

log "apply $(real_path "$CONTENT_DIR") -> $TARGET_ROOT"
mapfile -d '' -t files < <(managed_files "$CONTENT_DIR")
if [ ${#files[@]} -eq 0 ]; then
    if git -C "$CONTENT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        warn "content directory is inside a Git worktree but NOTHING under it is tracked; nothing to deploy (git add your files)"
    else
        warn "content directory is empty; nothing to deploy"
    fi
fi
for rel in "${files[@]+"${files[@]}"}"; do
    apply_file "${rel#"$CONTENT_DIR"/}"
done

if [ ${#files[@]} -gt 0 ]; then
    info "$installed installed, $updated updated, $errors problem(s)"
else
    info "no managed files"
fi
[ "$errors" = 0 ] || exit 1
