#!/bin/bash
# The tests of PostgreSQL, on a server of their own. The arguments are those of
# make in the source tree ('check' without any), or of meson test:
#   pgdev test pg18 postgres -- check-world
#   pgdev test pg18 postgres -- -C src/test/isolation check
. "$PGDEV_LIB"

cd "$PGDEV_SRC_DIR/postgresql"
status=0
if [ "${PG_BUILD_SYSTEM:-autotools}" = meson ]; then
	[ $# -gt 0 ] || set -- --suite setup --suite regress
	meson test -C build --print-errorlogs "$@" || status=$?
else
	[ $# -gt 0 ] || set -- check
	make -j"$PGDEV_JOBS" "$@" || status=$?
fi
# The differences are in the source tree: keep those of this run
find . -name regression.diffs -newer "$PGDEV_TEST_DIR" -size +0 2> /dev/null | while read -r file; do
	cp "$file" "$PGDEV_TEST_DIR/$(dirname "${file#./}" | tr / _).diffs"
done
exit $status
