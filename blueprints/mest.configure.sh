#!/bin/bash
# mest, multi-entry search trees, which the tests of mobilitydb_mest need. Settings:
#   MEST_GIT_REPO  the repository that the worktree is made from
#   MEST_GIT_REF   a branch, tag or commit
. "$PGDEV_LIB"

src_dir="$PGDEV_SRC_DIR/mest"
get_git worktree "${MEST_GIT_REF:-master}" "$src_dir" "${MEST_GIT_REPO:-$HOME/git/mest}" https://github.com/MobilityDB/mest.git
report_source "$src_dir"
