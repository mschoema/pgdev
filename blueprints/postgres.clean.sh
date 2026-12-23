#!/bin/bash
. "$PGDEV_LIB"

src_dir="$PGDEV_SRC_DIR/postgresql"
has_build "$src_dir" || exit 0
cd "$src_dir"
rm -rf build
if [ -f src/Makefile.global ]; then make -s clean; fi
