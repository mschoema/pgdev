#!/bin/bash
. "$PGDEV_LIB"

echo "--- Building MobilityDB ---"
[ "${MOBILITYDB_BUILD_TYPE:-Release}" = Debug ] || share_ccache

cd "$PGDEV_INSTANCE_DIR/build-mobilitydb"
make -j"$PGDEV_JOBS"
make install
