#!/bin/bash
. "$PGDEV_LIB"

if has_build "$PGDEV_SRC_DIR/mest"; then
	make -s -C "$PGDEV_SRC_DIR/mest" clean PG_CONFIG="$PGDEV_INSTALL_DIR/bin/pg_config"
fi
