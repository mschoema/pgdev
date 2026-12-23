#!/bin/bash
. "$PGDEV_LIB"

echo "--- Building PostgreSQL (${PG_BUILD_SYSTEM:-autotools}) ---"
[ "${PG_BUILD_TYPE:-release}" = debug ] || share_ccache

cd "$PGDEV_SRC_DIR/postgresql"
case "${PG_BUILD_SYSTEM:-autotools}" in
	autotools)
		make -j"$PGDEV_JOBS" world-bin
		make install-world-bin
		;;
	meson)
		ninja -C build -j"$PGDEV_JOBS"
		ninja -C build install
		;;
esac
