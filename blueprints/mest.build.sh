#!/bin/bash
. "$PGDEV_LIB"

echo "--- Building mest ---"
cd "$PGDEV_SRC_DIR/mest"
make -j"$PGDEV_JOBS" PG_CONFIG="$PGDEV_INSTALL_DIR/bin/pg_config"
make install PG_CONFIG="$PGDEV_INSTALL_DIR/bin/pg_config"
