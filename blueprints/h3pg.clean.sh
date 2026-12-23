#!/bin/bash
. "$PGDEV_LIB"

if has_build "$PGDEV_SRC_DIR/h3-pg"; then rm -rf "$PGDEV_SRC_DIR/h3-pg/build"; fi
