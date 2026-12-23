#!/bin/bash
# PostGIS. Settings:
#   POSTGIS_SOURCE_METHOD   tarball, worktree or clone
#   POSTGIS_VERSION         for a tarball: 3.6.4, or 3.6 for its newest release
#   POSTGIS_GIT_REF         for the others: a branch, tag or commit
#   POSTGIS_GIT_REPO        the repository that a worktree is made from
#   POSTGIS_GIT_UPSTREAM    the URL of a clone
#   POSTGIS_CFLAGS          the compiler flags. PostGIS adds -O2 at the end
#   POSTGIS_CONFIGURE_ARGS  more arguments for configure
. "$PGDEV_LIB"

src_dir="$PGDEV_SRC_DIR/postgis"
case "${POSTGIS_SOURCE_METHOD:-tarball}" in
	tarball)
		version="${POSTGIS_VERSION:-3.6}"
		if [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]]; then
			present=$(cat "$notes_dir/postgis" 2> /dev/null || true)
			if [ -d "$src_dir" ] && [ "${present%.*}" = "$version" ]; then
				version=$present
			else
				version=$(newest_version "$version" https://download.osgeo.org/postgis/source/ postgis-)
			fi
		fi
		get_tarball "$version" "$src_dir" "https://download.osgeo.org/postgis/source/postgis-$version.tar.gz" \
			"https://postgis.net/stuff/postgis-$version.tar.gz.md5"
		;;
	worktree|clone)
		version="${POSTGIS_GIT_REF:-master}"
		get_git "$POSTGIS_SOURCE_METHOD" "$version" "$src_dir" "${POSTGIS_GIT_REPO:-$HOME/git/postgis}" \
			"${POSTGIS_GIT_UPSTREAM:-https://github.com/postgis/postgis.git}"
		;;
	*) fail "Unknown POSTGIS_SOURCE_METHOD '$POSTGIS_SOURCE_METHOD'. Use tarball, worktree or clone." ;;
esac
report_source "$src_dir"
echo "--- Configuring PostGIS $version ---"

eval "more_args=(${POSTGIS_CONFIGURE_ARGS:-})"
cd "$src_dir"
[ -x configure ] || ./autogen.sh
export CFLAGS="${POSTGIS_CFLAGS:--O2 -g -pipe -march=native}"
if [ "$(uname)" = Linux ]; then
	# From 3.6.5 on, raster2pgsql is linked with our libpq and with the GDAL of the
	# system, which on Fedora wants symbols that only the libpq of the system has.
	# That is the one it loads, so the linker can leave them.
	CFLAGS="$CFLAGS -Wl,--allow-shlib-undefined"
fi
./configure --prefix="$PGDEV_INSTALL_DIR" --with-pgconfig="$PGDEV_INSTALL_DIR/bin/pg_config" ${more_args[@]+"${more_args[@]}"}
clean_if_changed postgis "$CFLAGS ${POSTGIS_CONFIGURE_ARGS:-} $("$PGDEV_INSTALL_DIR/bin/pg_config" --version --configure)"
