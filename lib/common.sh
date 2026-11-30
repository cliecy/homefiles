# shellcheck shell=bash
# lib/common.sh — shared helpers for apply.sh / sync.sh. Source, do not execute.
#
# Only the helpers both entry points actually use live here. System-level
# helpers (package lists, /etc installs, distro detection) are intentionally
# absent until a real second consumer needs them.

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 2; }
have() { command -v "$1" >/dev/null 2>&1; }

# run COMMAND… — execute, or only print under DRY_RUN=1.
# Every write in this framework goes through run(), so --dry-run writes nothing.
run() {
    if [ "${DRY_RUN:-0}" = 1 ]; then
        printf '    [dry-run] %s\n' "$*"
    else
        "$@"
    fi
}

# real_path DIR — canonical path (symlinks resolved) of an existing directory.
real_path() { (cd "$1" 2>/dev/null && pwd -P) || return 1; }

# managed_files CONTENT_DIR — enumerate the managed file set as the relative
# paths of plain files and symlinks, NUL-separated on stdout. The SAME rule
# is used by apply and sync, so nothing can be deployed that sync will not
# pull back, and vice versa:
#   * CONTENT_DIR inside a Git worktree → only Git-tracked entries under it
#     (untracked drafts stay undeployed; a worktree with nothing tracked
#     deploys nothing — callers should warn),
#   * plain directory → every file and symlink it contains.
# Fails loudly if CONTENT_DIR is missing or unreadable.
managed_files() {
    local root=$1
    [ -d "$root" ] || die "content directory not found: $root"
    if git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        git -C "$root" ls-files -z -- . || die "git ls-files failed in $root"
        return 0
    fi
    find "$root" \( -type f -o -type l \) -print0 | sort -z \
        || die "cannot enumerate $root"
}

# ensure_parent ROOT RELPATH — make sure the parent directory chain of
# ROOT/RELPATH exists, building it step by step and refusing to descend
# through a symlink that resolves outside ROOT (a ~/.config → /etc style
# escape). Prints the parent's canonical path on stdout, or returns non-zero
# with a message on stderr. Used by BOTH directions (target root and content
# dir): neither may be written outside its own tree through a parent link.
ensure_parent() {
    local root=$1 root_real rel dir part
    root_real=$(real_path "$root") || { printf 'cannot resolve %s\n' "$root" >&2; return 1; }
    rel=${2#"${root%/}"/}
    case $rel in
        */*) dir=${rel%/*} ;;
        *)   printf '%s' "$root_real"; return 0 ;;
    esac
    local parent=$root_real
    set -f                       # component names may contain glob characters
    local IFS=/
    for part in $dir; do
        [ -n "$part" ] || continue
        parent=$parent/$part
        if [ -L "$parent" ]; then
            parent=$(real_path "$parent") || { set +f; return 1; }
            case $parent in
                "$root_real"|"$root_real"/*) ;;
                *)  printf 'refusing: %q resolves outside %s\n' "$part" "$root" >&2; set +f; return 1 ;;
            esac
        elif [ -d "$parent" ]; then
            :
        elif [ -e "$parent" ]; then
            printf 'refusing: %q is not a directory\n' "$part" >&2; set +f; return 1
        else
            run mkdir -- "$parent" || { set +f; return 1; }
        fi
    done
    set +f
    printf '%s' "$parent"
}
