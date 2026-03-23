#!/bin/bash
set -e

pg_git_ref="${PG_GIT_REF:-master}"
pg_git_repo="${PG_GIT_REPO:-$HOME/git/postgres}"
pg_git_upstream="${PG_GIT_UPSTREAM:-https://git.postgresql.org/git/postgresql.git}"

# Auto-detect mode: worktree if local repo exists, clone otherwise
if [ -z "${PG_GIT_MODE:-}" ]; then
	if git -C "$pg_git_repo" rev-parse --git-dir &>/dev/null; then
		pg_git_mode="worktree"
	else
		pg_git_mode="clone"
	fi
else
	pg_git_mode="$PG_GIT_MODE"
fi

src_dir="$PGDEV_SRC_DIR/postgresql"

echo "--- Configuring PostgreSQL (git: $pg_git_ref, mode: $pg_git_mode) ---"

# --- Get Source ---
if [ -d "$src_dir" ]; then
	echo "Source directory already exists, skipping."
else
	case "$pg_git_mode" in
		worktree)
			local_branch="pgdev/$(basename "$PGDEV_INSTANCE_DIR")"
			echo "Creating worktree from $pg_git_repo at '$pg_git_ref' (branch: $local_branch)..."
			git -C "$pg_git_repo" worktree add -b "$local_branch" "$src_dir" "$pg_git_ref"

			# If the ref is a branch with a remote upstream, track the same upstream
			upstream_remote=$(git -C "$pg_git_repo" config --get "branch.$pg_git_ref.remote" 2>/dev/null || true)
			upstream_merge=$(git -C "$pg_git_repo" config --get "branch.$pg_git_ref.merge" 2>/dev/null || true)
			if [ -n "$upstream_remote" ] && [ -n "$upstream_merge" ]; then
				remote_ref="$upstream_remote/$(basename "$upstream_merge")"
				echo "Setting upstream to $remote_ref..."
				git -C "$src_dir" branch --set-upstream-to="$remote_ref"
			fi
			;;
		clone)
			echo "Cloning from $pg_git_upstream at '$pg_git_ref'..."
			git clone --branch "$pg_git_ref" "$pg_git_upstream" "$src_dir"
			;;
		*)
			echo "Error: Unknown PG_GIT_MODE '$pg_git_mode'. Use 'worktree' or 'clone'." >&2
			exit 1
			;;
	esac
fi

# --- Configure ---
cd "$src_dir"

# Set flags for a development build. -g is included for useful backtraces.
export CFLAGS="-O2 -g -pipe -march=native"

./configure --prefix="$PGDEV_INSTALL_DIR" --with-lz4
