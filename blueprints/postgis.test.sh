#!/bin/bash
# The SQL tests of PostGIS, on the server of the instance, which must run. The
# arguments are those of make in the source tree:
#   pgdev test pg18 postgis -- check-regress TESTS=regress/core/affine RUNTESTFLAGS=--extension
. "$PGDEV_LIB"

pg_isready -q || fail "The server does not run: pgdev start $PGDEV_INSTANCE"
export PGIS_REG_TMPDIR="$PGDEV_TEST_DIR/tmp"
[ $# -gt 0 ] || set -- installcheck-base
make -C "$PGDEV_SRC_DIR/postgis" "$@"
