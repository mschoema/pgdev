#!/bin/bash
. "$PGDEV_LIB"

build_dir="$PGDEV_INSTANCE_DIR/build-mobilitydb"
if has_build "$build_dir"; then rm -rf "$build_dir"; fi
