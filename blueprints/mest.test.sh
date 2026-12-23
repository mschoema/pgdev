#!/bin/bash
# The tests of mest, on the server of the instance, which must run.
. "$PGDEV_LIB"

pg_isready -q || fail "The server does not run: pgdev start $PGDEV_INSTANCE"
make -C "$PGDEV_SRC_DIR/mest" installcheck PG_CONFIG="$PGDEV_INSTALL_DIR/bin/pg_config" "$@"
