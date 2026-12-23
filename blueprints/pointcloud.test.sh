#!/bin/bash
# The tests of pgPointCloud, on the server of the instance, which must run.
. "$PGDEV_LIB"

pg_isready -q || fail "The server does not run: pgdev start $PGDEV_INSTANCE"
[ $# -gt 0 ] || set -- installcheck
make -C "$PGDEV_SRC_DIR/pointcloud" "$@"
