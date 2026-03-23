#!/bin/bash
set -e

echo "--- Building PostgreSQL (git) ---"

cd "$PGDEV_SRC_DIR/postgresql"

# Build and install PostgreSQL and its bundled extensions
make -j$(nproc) world-bin
make install-world-bin
