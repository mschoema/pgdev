#!/bin/bash
# MobilityDB. Settings:
#   MOBILITYDB_SRC         the source directory, such as a git worktree. Without
#                          it: ~/git/mobilitydb if there is one, or else a release
#   MOBILITYDB_VERSION     that release
#   MOBILITYDB_BUILD_TYPE  Release or Debug
#   MOBILITYDB_CMAKE_ARGS  more arguments for cmake, such as -DALL=ON
. "$PGDEV_LIB"

check_choice MOBILITYDB_BUILD_TYPE "${MOBILITYDB_BUILD_TYPE:-Release}" Release Debug RelWithDebInfo MinSizeRel
get_mobilitydb "${MOBILITYDB_SRC:-}" "${MOBILITYDB_VERSION:-1.3.3}"
report_source "$mobilitydb_src"
echo "--- Configuring MobilityDB ($mobilitydb_src, ${MOBILITYDB_BUILD_TYPE:-Release}) ---"

args=(-DCMAKE_BUILD_TYPE="${MOBILITYDB_BUILD_TYPE:-Release}"
	-DCMAKE_EXPORT_COMPILE_COMMANDS=ON
	-DPOSTGRESQL_BIN="$PGDEV_INSTALL_DIR/bin"
	-DCMAKE_INSTALL_PREFIX="$PGDEV_INSTALL_DIR")
# The H3 library of the component h3, if the instance has it
h3="$PGDEV_INSTANCE_DIR/h3"
if [ -d "$h3" ]; then
	args+=(-DH3_LIBRARY="$h3/lib/libh3.so" -DH3_INCLUDE_DIR="$h3/include/h3" -DCMAKE_INSTALL_RPATH="$h3/lib")
fi
eval "more_args=(${MOBILITYDB_CMAKE_ARGS:-})"

# The build is in the instance, so that each instance can build the same source.
# Without the old cache, an option that was taken out of the settings is off again.
build_dir="$PGDEV_INSTANCE_DIR/build-mobilitydb"
rm -f "$build_dir/CMakeCache.txt"
cmake -S "$mobilitydb_src" -B "$build_dir" "${args[@]}" ${more_args[@]+"${more_args[@]}"}

require_preload postgis-3
