#!/bin/bash
# h3-pg, the extension h3 that the H3 types of MobilityDB require. Settings:
#   H3PG_GIT_REF       a tag: the one in h3-pg/H3PG_REVISION of MobilityDB
#   H3PG_GIT_UPSTREAM  the URL of the repository
. "$PGDEV_LIB"

src_dir="$PGDEV_SRC_DIR/h3-pg"
get_git clone "${H3PG_GIT_REF:-v4.2.3}" "$src_dir" "" "${H3PG_GIT_UPSTREAM:-https://github.com/postgis/h3-pg.git}" \
	--depth 1 --recurse-submodules
report_source "$src_dir"
echo "--- Configuring h3-pg ---"

# It links an H3 library of its own, and installs that too: with this prefix it
# stays in the build directory, where MobilityDB does not find it. The extension
# goes where pg_config says.
cmake -S "$src_dir" -B "$src_dir/build" \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_INSTALL_PREFIX="$src_dir/build/h3-core" \
	-DPostgreSQL_CONFIG="$PGDEV_INSTALL_DIR/bin/pg_config"
