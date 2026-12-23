#!/bin/bash
. "$PGDEV_LIB"

echo "--- Building PostGIS ---"
[ "${PG_BUILD_TYPE:-release}" = debug ] || share_ccache

cd "$PGDEV_SRC_DIR/postgis"
make -j"$PGDEV_JOBS"
make install
