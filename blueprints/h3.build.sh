#!/bin/bash
# The H3 library, in the release that MobilityDB requires, which can be newer
# than that of the system. Built by the script that the CI of MobilityDB uses.
# It has a prefix of its own: MobilityDB puts the parent of the directory with
# the H3 headers on its include path, and in that of PostgreSQL there is the
# pgtypes.h of ecpg, which hides the one of MobilityDB. Settings:
#   MOBILITYDB_SRC      the source of MobilityDB, which says the release
#   MOBILITYDB_VERSION  or else the release of MobilityDB
. "$PGDEV_LIB"

get_mobilitydb "${MOBILITYDB_SRC:-}" "${MOBILITYDB_VERSION:-1.3.3}"
script="$mobilitydb_src/.github/scripts/install-h3.sh"
[ -f "$script" ] || fail "This MobilityDB has no $script: it takes the H3 library of the system."

wanted=$(sed -n 's/^ *set(H3_REQUIRED_VERSION "\([0-9.]*\)").*/\1/p' "$mobilitydb_src/CMakeLists.txt")
present=$(sed -n 's/^#define H3_VERSION_\(MAJOR\|MINOR\|PATCH\) *//p' "$PGDEV_INSTANCE_DIR/h3/include/h3/h3api.h" 2> /dev/null | paste -sd. - || true)
if [ -n "$wanted" ] && [ "$wanted" = "$present" ]; then
	echo "H3 $present is there already"
	exit 0
fi
echo "--- Building H3 $wanted ---"
# The script leaves its source and build in a temporary directory
export TMPDIR="$PGDEV_SRC_DIR/h3-build"
mkdir -p "$TMPDIR"
bash "$script" "$PGDEV_INSTANCE_DIR/h3" -DCMAKE_INSTALL_LIBDIR=lib
rm -rf "$TMPDIR"
