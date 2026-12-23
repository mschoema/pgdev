#!/bin/bash
. "$PGDEV_LIB"

if has_build "$PGDEV_SRC_DIR/pointcloud"; then rm -rf "$PGDEV_SRC_DIR/pointcloud"; fi
