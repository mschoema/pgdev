#!/bin/bash
# The tests of h3-pg, on a server of their own. The arguments are those of ctest.
. "$PGDEV_LIB"

ctest --test-dir "$PGDEV_SRC_DIR/h3-pg/build" --output-on-failure "$@"
