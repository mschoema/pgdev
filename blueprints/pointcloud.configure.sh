#!/bin/bash
# pgPointCloud, the extension pointcloud that the point cloud types of MobilityDB
# require, from the copy in the source of MobilityDB. Settings:
#   MOBILITYDB_SRC      the source of MobilityDB
#   MOBILITYDB_VERSION  or else the release of MobilityDB
#   POINTCLOUD_CFLAGS   the compiler flags
. "$PGDEV_LIB"

get_mobilitydb "${MOBILITYDB_SRC:-}" "${MOBILITYDB_VERSION:-1.3.3}"
[ -d "$mobilitydb_src/pointcloud-pg" ] || fail "$mobilitydb_src has no pointcloud-pg directory"
src_dir="$PGDEV_SRC_DIR/pointcloud"
echo "--- Configuring pgPointCloud ($mobilitydb_src/pointcloud-pg) ---"

# Copied again each time: a build in place would leave its files in that source
rm -rf "$src_dir"
mkdir -p "$src_dir"
if [ -e "$mobilitydb_src/.git" ]; then
	git -C "$mobilitydb_src" archive HEAD:pointcloud-pg | tar -x -C "$src_dir"
else
	cp -R "$mobilitydb_src/pointcloud-pg/." "$src_dir/"
fi
report_source "$src_dir"

cd "$src_dir"
./autogen.sh
export CFLAGS="${POINTCLOUD_CFLAGS:--O2 -g -pipe}"
./configure --with-pgconfig="$PGDEV_INSTALL_DIR/bin/pg_config"
