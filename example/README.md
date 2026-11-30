# Example content directory

A fictional configuration demonstrating the apply/sync round trip:

    ../apply.sh --content home          # deploy into $HOME
    ~/.local/bin/example-counter        # the "app" saves state by rename
    ../sync.sh  --content home --dry-run
    ../sync.sh  --content home          # record the change; then git add/commit

Points it exercises: plain files, a tracked symlink (`current-theme`),
executables (mode is preserved), a filename with spaces, and a program that
saves by renaming a temp file onto its config (`selfcounter/state.ini`) —
the rename would replace a symlink planted at that path, but the plain file
homefiles deployed is simply updated: apply restores the seed (grown
version backed up), sync keeps the change.

Try `--dry-run` first; no step writes anything under --dry-run.
