#!/bin/bash
. "$PGDEV_LIB"

echo "--- Building h3-pg ---"
cd "$PGDEV_SRC_DIR/h3-pg"
cmake --build build -j"$PGDEV_JOBS"
cmake --install build
