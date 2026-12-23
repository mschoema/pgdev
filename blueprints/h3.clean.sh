#!/bin/bash
. "$PGDEV_LIB"

# The build script compares this file with the release it needs. The library
# stays until the new one is there.
rm -f "$PGDEV_INSTANCE_DIR/h3/include/h3/h3api.h"
