#!/usr/bin/env bash
# tests/run.sh — acceptance tests for the apply/sync round trip, run against
# temporary roots and content directories. No network, no root, no $HOME
# access: everything goes through --root/--content flags.
#
# Covers the contract from README.md:
#   dry-run zero writes, first apply, idempotent re-apply, overwrite backup
#   (unique per run, same-second safe), sync back, missing-in-target kept,
#   unmanaged neighbours untouched, Git-managed scope (subdir + untracked
#   drafts + worktree-deleted entries), filenames with spaces, symlinks
#   including dangling ones, and the parent-symlink escape guard.
set -u
FRAMEWORK=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
APPLY=$FRAMEWORK/apply.sh
SYNC=$FRAMEWORK/sync.sh

pass=0 fail=0
ok()   { pass=$((pass+1)); printf '  PASS  %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf '  FAIL  %s\n' "$1"; }
check() { # check DESCRIPTION EXPECTED_ACTUAL
    [ "$2" = "$3" ] && ok "$1" || { bad "$1"; printf '        expected: %s\n        actual:   %s\n' "$2" "$3"; }
}
check_file() { check "$1" "$2" "$( { cat -- "$3" 2>/dev/null || printf '(missing)'; } )"; }
exists()   { [ -e "$1" ] || [ -L "$1" ]; }
check_yes() { exists "$2" && ok "$1" || bad "$1"; }
check_no()  { exists "$2" && bad "$1" || ok "$1"; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fresh_root()   { local d=$TMP/$1; rm -rf "$d"; mkdir -p "$d"; printf '%s' "$d"; }

# fresh fixture: plain (non-Git) content directory with a full range of types
make_content() {
    local d=$TMP/$1
    rm -rf "$d"
    mkdir -p "$d/.config/example-app/themes" "$d/.config/selfcounter" "$d/.local/bin" "$d/documents"
    printf 'theme = "dark"\n[cursor]\nblink = true\n' > "$d/.config/example-app/settings.toml"
    printf '[faint]\nname = "dark"\n'           > "$d/.config/example-app/themes/dark.toml"
    ln -sfn themes/dark.toml "$d/.config/example-app/current-theme"
    printf 'runs=0\n'                           > "$d/.config/selfcounter/state.ini"
    ln -sfn /nonexistent-target-xyz "$d/.config/dangling"
    printf '#!/bin/sh\necho tool\n' > "$d/.local/bin/example-tool"
    chmod 755 "$d/.local/bin/example-tool"
    printf 'notes\n' > "$d/documents/notes with spaces.md"
    printf '%s' "$d"
}

R=$(fresh_root root1)
C=$(make_content content1)

echo "== 1. dry-run writes nothing (not even a backup directory) =="
"$APPLY" --content "$C" --root "$R" --dry-run >"$TMP/o" 2>&1
check "dry-run exit code" 0 $?
check_no "dry-run created nothing anywhere in root" "$R/.config"
check_no "dry-run created no backup dir" "$R/.local"
check_yes "dry-run printed its plan" "$TMP/o"

echo "== 2. first apply deploys every managed file =="
"$APPLY" --content "$C" --root "$R" >"$TMP/o" 2>&1
check "apply exit code" 0 $?
check_file "plain file deployed" "$(cat "$C/.config/example-app/settings.toml")" "$R/.config/example-app/settings.toml"
check_file "nested file deployed" "$(cat "$C/.config/example-app/themes/dark.toml")" "$R/.config/example-app/themes/dark.toml"
check_yes "symlink deployed" "$R/.config/example-app/current-theme"
check "symlink target matches" "themes/dark.toml" "$(readlink "$R/.config/example-app/current-theme")"
check_yes "dangling symlink deployed as a link" "$R/.config/dangling"
check "dangling link target" "/nonexistent-target-xyz" "$(readlink "$R/.config/dangling")"
check_yes "spaces filename deployed" "$R/documents/notes with spaces.md"
[ -x "$R/.local/bin/example-tool" ] && ok "mode preserved (executable)" || bad "mode preserved (executable)"
check_no "no backup dir after a fresh install (nothing was overwritten)" "$R/.local/state"

echo "== 3. second apply on an unchanged tree is a no-op =="
"$APPLY" --content "$C" --root "$R" >"$TMP/o2" 2>&1
check "second apply exit code" 0 $?
check "no install/update lines on re-run" 0 "$(grep -cE 'install ~/|update  ~/' "$TMP/o2")"
check_no "still no backup dir" "$R/.local/state"

echo "== 4. overwrite backs the old file up; same-second runs get distinct dirs =="
printf 'theme = "grown-by-app"\n' > "$R/.config/example-app/settings.toml"
"$APPLY" --content "$C" --root "$R" >"$TMP/o3" 2>&1
B1=$(find "$R/.local/state/homefiles/backup" -mindepth 1 -maxdepth 1 -type d)
check "overwritten target restored to content version" "$(cat "$C/.config/example-app/settings.toml")" "$(cat "$R/.config/example-app/settings.toml")"
check_file "first backup holds the grown version" 'theme = "grown-by-app"' "$B1/.config/example-app/settings.toml"
printf 'theme = "grown again"\n' > "$R/.config/example-app/settings.toml"
"$APPLY" --content "$C" --root "$R" >"$TMP/o4" 2>&1   # same second on purpose
check "number of distinct backup dirs (no same-second clobber)" 2 "$(find "$R/.local/state/homefiles/backup" -mindepth 1 -maxdepth 1 -type d | wc -l)"
check_file "FIRST backup stayed intact" 'theme = "grown-by-app"' "$B1/.config/example-app/settings.toml"
B2=$(find "$R/.local/state/homefiles/backup" -mindepth 1 -maxdepth 1 -type d ! -path "$B1")
check_file "second backup holds the newest old version" 'theme = "grown again"' "$B2/.config/example-app/settings.toml"

echo "== 5. sync pulls target changes back; unmanaged neighbours untouched =="
printf 'theme = "sync-me"\n' > "$R/.config/example-app/settings.toml"
t=$(mktemp "$R/.config/selfcounter/.state.XXXXXX")   # the app saves by rename:
printf 'runs=42\n' > "$t"                               # temp file, then
mv -f "$t" "$R/.config/selfcounter/state.ini"          # replace the config path
ln -sfn themes/dark.toml.zzz "$R/.config/example-app/current-theme"
printf 'unmanaged\n' > "$R/unmanaged-neighbour.txt"
"$SYNC" --content "$C" --root "$R" >"$TMP/o5" 2>&1
check "sync exit code" 0 $?
check_file "changed file pulled back" 'theme = "sync-me"' "$C/.config/example-app/settings.toml"
check_file "rename-saved state pulled back" 'runs=42' "$C/.config/selfcounter/state.ini"
check "changed symlink pulled back" "themes/dark.toml.zzz" "$(readlink "$C/.config/example-app/current-theme")"
check_no "unmanaged file NOT copied into content" "$C/unmanaged-neighbour.txt"
check_yes "unmanaged file still in root" "$R/unmanaged-neighbour.txt"
check_file "spaces filename synced" 'notes' "$C/documents/notes with spaces.md"

echo "== 6. deleted-from-target is reported and the content copy is kept =="
rm "$R/.config/dangling"
"$SYNC" --content "$C" --root "$R" >"$TMP/o6" 2>&1
grep -q "missing from target, content copy kept" "$TMP/o6" && ok "warns about missing target file" || bad "warns about missing target file"
check_yes "content copy kept after delete on target" "$C/.config/dangling"

echo "== 7. Git-managed scope: subdir content, untracked drafts, worktree deletions =="
OUTER=$TMP/outer-repo
rm -rf "$OUTER"
mkdir -p "$OUTER/home/.config/example-app" "$OUTER/other"
printf 'versioned\n' > "$OUTER/home/.config/example-app/settings.toml"
printf 'do not deploy\n' > "$OUTER/other/foreign.txt"
git -C "$OUTER" init -q 2>/dev/null
git -C "$OUTER" add home other
git -C "$OUTER" -c user.email=tests@localhost -c user.name=tests commit -qm init
printf 'untracked draft\n' > "$OUTER/home/.config/example-app/draft.txt"   # created AFTER the commit
R2=$(fresh_root root2)
"$APPLY" --content "$OUTER/home" --root "$R2" >"$TMP/o7" 2>&1
check "git-subdir apply exit code" 0 $?
check_yes "tracked file in subdir deployed" "$R2/.config/example-app/settings.toml"
check_no "untracked draft NOT deployed" "$R2/.config/example-app/draft.txt"
check_no "tracked file OUTSIDE the content subdir NOT deployed" "$R2/other"
printf 'changed on target\n' > "$R2/.config/example-app/settings.toml"
"$SYNC" --content "$OUTER/home" --root "$R2" >"$TMP/o7sync" 2>&1
check "git-subdir sync exit code" 0 $?
check "synced tracked file shows as modified in git" " M home/.config/example-app/settings.toml" "$(git -C "$OUTER" status --porcelain -- home/.config/example-app/settings.toml)"
check "untracked file stays untracked (not picked up)" "?? home/.config/example-app/draft.txt" "$(git -C "$OUTER" status --porcelain -- home/.config/example-app/draft.txt)"
rm "$OUTER/home/.config/example-app/settings.toml"       # deleted in worktree, still in index
R3=$(fresh_root root3)
"$APPLY" --content "$OUTER/home" --root "$R3" >"$TMP/o7del" 2>&1
check "worktree-deleted tracked entry makes apply fail loudly" 1 $?
grep -q "missing from the worktree" "$TMP/o7del" && ok "reports the worktree-deleted entry" || bad "reports the worktree-deleted entry"

echo "== 8. parent-symlink escape guard =="
C8=$TMP/content-escape
rm -rf "$C8"; mkdir -p "$C8/.config/escape"
printf 'pwned\n' > "$C8/.config/escape/pwned.txt"
printf 'fine\n'   > "$C8/.config/ok.txt"
R4=$(fresh_root root4)
OUTSIDE=$TMP/outside; rm -rf "$OUTSIDE"; mkdir -p "$OUTSIDE"
mkdir -p "$R4/.config"
ln -sfn "$OUTSIDE" "$R4/.config/escape"
"$APPLY" --content "$C8" --root "$R4" >"$TMP/o8" 2>&1
check "escape makes apply exit non-zero" 1 $?
check_no "nothing written through the escaped link" "$OUTSIDE/pwned.txt"
check_yes "non-escaping sibling still deployed" "$R4/.config/ok.txt"
grep -q "escape guard refused" "$TMP/o8" && ok "says which file was refused" || bad "says which file was refused"
# the same guard protects the CONTENT side during sync: a Git tree whose
# tracked directory was replaced by a symlink pointing outside must not let
# sync write through it
OG=$TMP/outer-git-leak
rm -rf "$OG"; mkdir -p "$OG/sub"
printf 'original\n' > "$OG/sub/leak.txt"
git -C "$OG" init -q 2>/dev/null
git -C "$OG" add -A
git -C "$OG" -c user.email=tests@localhost -c user.name=tests commit -qm init
OUTSIDE2=$TMP/outside2; rm -rf "$OUTSIDE2"; mkdir -p "$OUTSIDE2"
rm -rf "$OG/sub"; ln -sfn "$OUTSIDE2" "$OG/sub"      # tracked dir -> symlink out
R5=$(fresh_root root5)
mkdir -p "$R5/sub"
printf 'stolen\n' > "$R5/sub/leak.txt"
"$SYNC" --content "$OG" --root "$R5" >"$TMP/o8sync" 2>&1
check "escape during sync exits non-zero" 1 $?
check_no "sync wrote nothing through the content-side link" "$OUTSIDE2/leak.txt"

echo "== 9. empty worktree deploys nothing but says why =="
EG=$TMP/empty-git
rm -rf "$EG"; mkdir -p "$EG"
git -C "$EG" init -q 2>/dev/null
R6=$(fresh_root root6)
"$APPLY" --content "$EG" --root "$R6" >"$TMP/o9" 2>&1
check "empty git content exit code" 0 $?
grep -q "NOTHING under it is tracked" "$TMP/o9" && ok "explains the empty-worktree situation" || bad "explains the empty-worktree situation"

echo
printf 'passed: %d, failed: %d\n' "$pass" "$fail"
[ "$fail" = 0 ]
