#!/usr/bin/env bash
# sync.sh — pull the live configuration from the target root (default: $HOME)
# back into the content directory. The other direction of apply.sh; both use
# exactly the same managed file set, so nothing can be pulled that was not
# deployed from the content.
#
#   sync.sh                                refresh every managed file
#   sync.sh --content ~/myconfig           your own content directory
#   sync.sh --root /tmp/fakehome --dry-run preview without writing
#
# Semantics (see README.md for the full contract):
#   * a managed file missing from the target is REPORTED; the content copy
#     is kept — sync never deletes,
#   * sync OVERWRITES the content copy. Run it inside a Git worktree so the
#     history is your safety net; in a plain (non-Git) content directory it
#     says so once and overwrites anyway — no backup is written into the
#     content tree,
#   * Git mode also implies: files you create on the target without adding
#     them to the content dir are NOT picked up (add them to the content and
#     commit, like any other change).
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$here/lib/common.sh"

DRY_RUN=0
CONTENT_DIR=""
TARGET_ROOT=""
usage() { sed -n '2,15p' "$0"; exit "${1:-0}"; }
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

git_mode=1
git -C "$CONTENT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 || git_mode=0

sync_file() {  # target → content
    local rel=$1 src dest parent target
    src=$TARGET_ROOT/$rel
    dest=$CONTENT_DIR/$rel
    if [ ! -e "$src" ] && [ ! -L "$src" ]; then
        warn "missing from target, content copy kept: $rel"
        return 0
    fi
    if [ -d "$src" ] && [ ! -L "$src" ]; then
        warn "target has a real directory where content manages a file: $rel (resolve by hand)"
        errors=$((errors+1)); return 0
    fi
    if [ -L "$src" ]; then
        target=$(readlink "$src")
        if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$target" ]; then return 0; fi
    elif [ -L "$dest" ]; then
        :  # link replaced by a plain file on the target: fall through, overwrite
    elif [ -f "$src" ] && [ -f "$dest" ] && cmp -s -- "$src" "$dest"; then
        return 0
    fi
    if [ -e "$dest" ] && [ ! -L "$dest" ] && [ -d "$dest" ]; then
        warn "content has a real directory where target has a file: $rel (resolve by hand)"
        errors=$((errors+1)); return 0
    fi
    parent=$(ensure_parent "$CONTENT_DIR" "$rel") \
        || { warn "escape guard refused $rel"; errors=$((errors+1)); return 0; }
    if [ "$DRY_RUN" = 1 ]; then
        info "would update content/$rel"
        return 0
    fi
    if [ $git_mode = 0 ] && [ "${git_note_done:-0}" = 0 ]; then
        warn "content directory is not under Git: the copy you are about to overwrite is unrecoverable (git init recommended)"
        git_note_done=1
    fi
    rm -f -- "$dest"
    mkdir -p -- "$(dirname "$dest")"
    cp -a -- "$src" "$dest"
    info "updated $rel"
    updated=$((updated+1))
}

log "sync $TARGET_ROOT -> $(real_path "$CONTENT_DIR")"
updated=0 errors=0 git_note_done=0
mapfile -d '' -t files < <(managed_files "$CONTENT_DIR")
if [ ${#files[@]} -eq 0 ] && [ $git_mode = 1 ]; then
    warn "content directory is inside a Git worktree but NOTHING under it is tracked; nothing to sync (git add your files)"
fi
for rel in "${files[@]+"${files[@]}"}"; do
    sync_file "${rel#"$CONTENT_DIR"/}"
done

[ ${#files[@]} -gt 0 ] && info "$updated updated, $errors problem(s)" || info "no managed files"
[ "$errors" = 0 ] || exit 1
