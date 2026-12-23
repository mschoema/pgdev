#!/bin/bash
# The SQL tests of MobilityDB, on a server of their own, with what is installed
# in the instance. An argument selects tests by a regular expression:
#   pgdev test pg18 mobilitydb -- tcbuffer
. "$PGDEV_LIB"

build_dir="$PGDEV_INSTANCE_DIR/build-mobilitydb"
script="$build_dir/mobilitydb/test/regress.cmake"
if [ ! -f "$script" ]; then
	# Releases up to 1.3 have one ctest for each file
	ctest --test-dir "$build_dir" --output-on-failure ${1:+-R "$1"}
	exit
fi

# The script of the build, with this directory for all that it writes: runs do
# not disturb each other, and their results stay
regress_dir=$(sed -n 's/^set(REGRESS_DIR "\(.*\)")$/\1/p' "$script")
[ -n "$regress_dir" ] || fail "No REGRESS_DIR in $script"
cp "$regress_dir/schedule" "$regress_dir/regress.conf" .
echo "jit = off" >> regress.conf
sed -e "s#$regress_dir#$PWD#g" -e "s#^set(TEST_TMPDIR .*#set(TEST_TMPDIR \"$PWD/server\")#" "$script" > regress.cmake
[ -z "${1-}" ] || export MOBILITYDB_TESTS=$1

status=0
cmake -P regress.cmake || status=$?
# The cluster is large and of no use any more; its log stays
rm -rf server/data
exit $status
