#!/bin/bash
set -e

src_dir="$PGDEV_SRC_DIR/postgresql"

# --- 1. Source Acquisition ---
case "${PG_SOURCE_METHOD:-tarball}" in
	tarball)
		pg_version="${PG_VERSION:-18.1}"
		pg_url="https://ftp.postgresql.org/pub/source/v$pg_version/postgresql-$pg_version.tar.gz"

		echo "--- Configuring PostgreSQL $pg_version (tarball, ${PG_BUILD_SYSTEM:-autotools}, ${PG_BUILD_TYPE:-release}) ---"

		if [ ! -d "$src_dir" ]; then
			cd "$PGDEV_SRC_DIR"
			wget "$pg_url"
			wget "$pg_url.md5"
			echo "Verifying checksum..."
			md5sum -c "postgresql-$pg_version.tar.gz.md5"
			mkdir -p "$src_dir"
			tar -xzf "postgresql-$pg_version.tar.gz" --strip-components=1 -C "$src_dir"
		fi
		;;

	worktree)
		pg_git_ref="${PG_GIT_REF:-master}"
		pg_git_repo="${PG_GIT_REPO:-$HOME/git/postgres}"

		echo "--- Configuring PostgreSQL (worktree: $pg_git_ref, ${PG_BUILD_SYSTEM:-autotools}, ${PG_BUILD_TYPE:-release}) ---"

		if [ ! -d "$src_dir" ]; then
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
		fi
		;;

	clone)
		pg_git_ref="${PG_GIT_REF:-master}"
		pg_git_upstream="${PG_GIT_UPSTREAM:-https://git.postgresql.org/git/postgresql.git}"

		echo "--- Configuring PostgreSQL (clone: $pg_git_ref, ${PG_BUILD_SYSTEM:-autotools}, ${PG_BUILD_TYPE:-release}) ---"

		if [ ! -d "$src_dir" ]; then
			echo "Cloning from $pg_git_upstream at '$pg_git_ref'..."
			git clone --branch "$pg_git_ref" "$pg_git_upstream" "$src_dir"
		fi
		;;

	*)
		echo "Error: Unknown PG_SOURCE_METHOD '${PG_SOURCE_METHOD}'. Use 'tarball', 'worktree', or 'clone'." >&2
		exit 1
		;;
esac

# --- 2. Configure ---
cd "$src_dir"

case "${PG_BUILD_SYSTEM:-autotools}" in
	autotools)
		case "${PG_BUILD_TYPE:-release}" in
			debug)
				export CFLAGS="-O0 -g3 -pipe -march=native"
				./configure --prefix="$PGDEV_INSTALL_DIR" --with-lz4 --enable-debug --enable-cassert
				;;
			*)
				export CFLAGS="-O2 -g -pipe -march=native"
				./configure --prefix="$PGDEV_INSTALL_DIR" --with-lz4
				;;
		esac
		;;

	meson)
		case "${PG_BUILD_TYPE:-release}" in
			debug)
				meson setup build --prefix="$PGDEV_INSTALL_DIR" -Dbuildtype=debug -Dcassert=true
				;;
			*)
				meson setup build --prefix="$PGDEV_INSTALL_DIR" -Dbuildtype=release
				;;
		esac
		;;

	*)
		echo "Error: Unknown PG_BUILD_SYSTEM '${PG_BUILD_SYSTEM}'. Use 'autotools' or 'meson'." >&2
		exit 1
		;;
esac
