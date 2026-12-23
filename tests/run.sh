#!/bin/bash
# Tests of pgdev. Usage: tests/run.sh
#
# They run in a temporary root with components that are quick to "build", so
# they take seconds and touch nothing in ~/pgdev. The tests of a server copy an
# installed PostgreSQL: PGDEV_TEST_PG, or else the first instance that has one.

set -u
repo=$(cd "$(dirname "$0")/.." && pwd)
if [ -z "${PGDEV_TEST_PG-}" ]; then
	for i in "$HOME"/pgdev/instances/*/install; do
		if "$i/bin/postgres" --version > /dev/null 2>&1; then PGDEV_TEST_PG=$i; break; fi
	done
fi
if ! "${PGDEV_TEST_PG-}/bin/postgres" --version > /dev/null 2>&1; then
	echo "No PostgreSQL that runs: set PGDEV_TEST_PG to an installation" >&2
	exit 1
fi
export PGDEV_TEST_PG

# On disk, next to where instances are: a copy costs no space on btrfs or xfs
root=$(mktemp -d "${PGDEV_TEST_DIR:-/var/tmp}/pgdev-test.XXXXXX")
export PGDEV_ROOT="$root/pgdev"
unset PGDEV_INSTANCE PGDATA PGPORT PGHOST PGDATABASE PG_VERSION PG_GIT_REF PG_GIT_REPO PG_BUILD_TYPE
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@localhost GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@localhost
instances="$PGDEV_ROOT/instances"
mkdir -p "$instances" "$PGDEV_ROOT/.core/templates"
for d in bin lib blueprints; do ln -s "$repo/$d" "$PGDEV_ROOT/.core/$d"; done

cleanup() {
	local i
	for i in "$instances"/*/; do
		[ -f "$i/data/postmaster.pid" ] && "$i/install/bin/pg_ctl" -D "$i/data" -m immediate stop > /dev/null 2>&1
	done
	rm -rf "$root"
}
trap cleanup EXIT

pgdev() { bash "$repo/bin/pgdev.sh" "$@" < /dev/null; }

passed=0; failed=0
pass() { passed=$((passed + 1)); }
fail() { failed=$((failed + 1)); echo "FAIL: $1"; [ -z "${2-}" ] || echo "$2" | tail -n 15 | sed 's/^/    /'; }
# succeeds "what" command...: the command must succeed; its output is in $out
succeeds() { local what=$1; shift; if out=$("$@" 2>&1); then pass; else fail "$what (exit $?)" "$out"; fi; }
# refuses "what" command...: the command must fail; its output is in $out
refuses() { local what=$1; shift; if out=$("$@" 2>&1); then fail "$what (it succeeded)" "$out"; else pass; fi; }
# has "what" text: $out holds the text
has() { case "$out" in *"$2"*) pass ;; *) fail "$1: no '$2' in" "$out" ;; esac; }
lacks() { case "$out" in *"$2"*) fail "$1: '$2' in" "$out" ;; *) pass ;; esac; }
# is "what" got wanted
is() { if [ "$2" = "$3" ]; then pass; else fail "$1: got '$2', not '$3'"; fi; }

# A template with one component, "pg": an installed PostgreSQL that is copied
template="$PGDEV_ROOT/.core/templates/pg"
mkdir "$template"
cat > "$template/01_pg.configure.sh" <<'EOS'
#!/bin/bash
echo "configuring pg"
EOS
cat > "$template/01_pg.build.sh" <<'EOS'
#!/bin/bash
set -e
cp -a --reflink=auto "$PGDEV_TEST_PG" "$PGDEV_INSTALL_DIR"
EOS
echo 'PG_VERSION="${PG_VERSION:-18.1}"' > "$template/pgdev.env"

for t in "$repo"/tests/*.test.sh; do
	echo "== $(basename "$t" .test.sh)"
	. "$t"
done
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
