#!/bin/bash
. "$PGDEV_LIB"

echo "--- Building pgPointCloud ---"
cd "$PGDEV_SRC_DIR/pointcloud"
make -j"$PGDEV_JOBS"
make install
