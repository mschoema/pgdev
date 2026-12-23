#!/bin/bash
. "$PGDEV_LIB"

src_dir="$PGDEV_SRC_DIR/postgis"
has_build "$src_dir" || exit 0
cd "$src_dir"
if [ -f GNUmakefile ]; then make -s clean; fi
