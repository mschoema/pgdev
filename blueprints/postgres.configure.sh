#!/bin/bash
# PostgreSQL. Settings:
#   PG_SOURCE_METHOD     tarball, worktree or clone
#   PG_VERSION           for a tarball: 18.7, or 18 for its newest release
#   PG_GIT_REF           for the others: a branch, tag or commit
#   PG_GIT_REPO          the repository that a worktree is made from
#   PG_GIT_UPSTREAM      the URL of a clone
#   PG_BUILD_SYSTEM      autotools or meson
#   PG_BUILD_TYPE        release, or debug: assertions and no optimization
#   PG_CFLAGS            instead of the compiler flags of the build type
#   PG_CONFIGURE_ARGS    more arguments for configure or meson setup
#   PG_WITH_OPENSSL      yes or no
#   PG_ENABLE_TAP_TESTS  yes or no
. "$PGDEV_LIB"

src_dir="$PGDEV_SRC_DIR/postgresql"
build_type="${PG_BUILD_TYPE:-release}"
check_choice PG_SOURCE_METHOD "${PG_SOURCE_METHOD:-tarball}" tarball worktree clone
check_choice PG_BUILD_SYSTEM "${PG_BUILD_SYSTEM:-autotools}" autotools meson
check_choice PG_BUILD_TYPE "$build_type" release debug
check_choice PG_WITH_OPENSSL "${PG_WITH_OPENSSL:-no}" yes no
check_choice PG_ENABLE_TAP_TESTS "${PG_ENABLE_TAP_TESTS:-no}" yes no

# --- 1. Source ---
case "${PG_SOURCE_METHOD:-tarball}" in
	tarball)
		version="${PG_VERSION:-18}"
		# The newest release when it is new; later, the one that is there
		if [[ "$version" =~ ^[0-9]+$ ]]; then
			present=$(tree_version "$src_dir")
			if [ -d "$src_dir" ] && [ "${present%%.*}" = "$version" ]; then
				version=$present
			else
				version=$(newest_version "$version" https://ftp.postgresql.org/pub/source/ v)
			fi
		fi
		url="https://ftp.postgresql.org/pub/source/v$version/postgresql-$version.tar.gz"
		get_tarball "$version" "$src_dir" "$url" "$url.md5"
		;;
	worktree|clone)
		version="${PG_GIT_REF:-master}"
		get_git "$PG_SOURCE_METHOD" "$version" "$src_dir" "${PG_GIT_REPO:-$HOME/git/postgres}" \
			"${PG_GIT_UPSTREAM:-https://git.postgresql.org/git/postgresql.git}"
		;;
esac
report_source "$src_dir"
echo "--- Configuring PostgreSQL $version (${PG_BUILD_SYSTEM:-autotools}, $build_type) ---"

# --- 2. Libraries ---
# On macOS, those of Homebrew are not where the compiler looks
use_homebrew() {
	local prefix
	if [ "$(uname)" = Darwin ] && command -v brew > /dev/null; then
		prefix=$(brew --prefix "$1" 2> /dev/null || true)
		if [ -n "$prefix" ]; then
			export CPPFLAGS="-I$prefix/include ${CPPFLAGS:-}"
			export LDFLAGS="-L$prefix/lib ${LDFLAGS:-}"
			export PKG_CONFIG_PATH="$prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
		fi
	fi
}
use_homebrew readline
if [ "${PG_WITH_OPENSSL:-no}" = yes ]; then use_homebrew openssl; fi

# --- 3. Configure ---
# The arguments of the user may have quotes
eval "more_args=(${PG_CONFIGURE_ARGS:-})"
cd "$src_dir"
case "${PG_BUILD_SYSTEM:-autotools}" in
	autotools)
		# --enable-depend: a change of a header compiles what includes it
		args=(--prefix="$PGDEV_INSTALL_DIR" --with-lz4 --enable-depend)
		flags="-O2 -g -pipe -march=native"
		if [ "$build_type" = debug ]; then
			args+=(--enable-debug --enable-cassert)
			flags="-O0 -g3 -pipe -march=native"
		fi
		[ "${PG_WITH_OPENSSL:-no}" != yes ] || args+=(--with-openssl)
		[ "${PG_ENABLE_TAP_TESTS:-no}" != yes ] || args+=(--enable-tap-tests)
		export CFLAGS="${PG_CFLAGS:-$flags}"
		./configure "${args[@]}" ${more_args[@]+"${more_args[@]}"}
		clean_if_changed postgresql "$CFLAGS ${args[*]} ${PG_CONFIGURE_ARGS:-}"
		;;
	meson)
		args=(--prefix="$PGDEV_INSTALL_DIR" -Dbuildtype="$build_type")
		[ "$build_type" != debug ] || args+=(-Dcassert=true)
		[ "${PG_WITH_OPENSSL:-no}" != yes ] || args+=(-Dssl=openssl)
		[ "${PG_ENABLE_TAP_TESTS:-no}" != yes ] || args+=(-Dtap_tests=enabled)
		[ -z "${PG_CFLAGS:-}" ] || args+=(-Dc_args="$PG_CFLAGS")
		# Without this, meson keeps the options of the first time
		[ ! -f build/build.ninja ] || args+=(--reconfigure)
		meson setup build "${args[@]}" ${more_args[@]+"${more_args[@]}"}
		;;
esac
