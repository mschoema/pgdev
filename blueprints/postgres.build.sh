#!/bin/bash
set -e

echo "--- Building PostgreSQL (${PG_BUILD_SYSTEM:-autotools}) ---"

cd "$PGDEV_SRC_DIR/postgresql"

case "${PG_BUILD_SYSTEM:-autotools}" in
	autotools)
		make -j$(nproc) world-bin
		make install-world-bin
		;;
	meson)
		cd build
		ninja -j$(nproc)
		ninja install
		;;
esac
