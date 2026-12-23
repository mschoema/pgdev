# clone, info, list and test
git init -q -b master "$root/src"; echo 1 > "$root/src/code"; git -C "$root/src" add -A; git -C "$root/src" commit -q -m first
t="$PGDEV_ROOT/templates/pg"
# A component with a library and a program that finds it by an absolute run path
cat > "$t/02_ext.configure.sh" <<'EOS'
#!/bin/bash
echo "source=$EXT_SRC" >> "$PGDEV_REPORT"
EOS
cat > "$t/02_ext.build.sh" <<'EOS'
#!/bin/bash
set -e
cd "$PGDEV_SRC_DIR"; lib="$PGDEV_INSTANCE_DIR/extlib/lib"; mkdir -p "$lib"
echo 'int answer(void) { return 42; }' > lib.c
echo '#include <stdio.h>
int answer(void); int main(void) { printf("%d\n", answer()); return 0; }' > app.c
gcc -shared -fPIC -o "$lib/libanswer.so" lib.c
gcc -o "$PGDEV_INSTALL_DIR/bin/app" app.c -L"$lib" -lanswer -Wl,-rpath,"/usr/lib:$lib"
echo "prefix = $PGDEV_INSTANCE_DIR/install; other = ${PGDEV_INSTANCE_DIR}-x/install" > "$PGDEV_INSTALL_DIR/paths.mk"
EOS
cat > "$t/02_ext.test.sh" <<'EOS'
#!/bin/bash
echo "ok 1 - $(psql -XAtc 'show port')"; echo "$PWD $*" > where
[ "${1-}" != fail ] || { echo "not ok 2 - broken"; exit 1; }
EOS
echo "EXT_SRC=\"\${EXT_SRC:-$root/src}\"" >> "$t/pgdev.env"
echo 'echo "requires_preload=auto_explain" >> "$PGDEV_INSTANCE_DIR/pgdev.manifest"' >> "$t/02_ext.configure.sh"

succeeds "create" pgdev create a pg -- --no-sync --data-checksums
pgdev conf a work_mem=5MB > /dev/null
pgdev psql a -Xqc "create table t as select 7 as x"
succeeds "clone" pgdev clone a a-b
succeeds "clone with the data of a running server" pgdev clone a with --with-data
pgdev stop a > /dev/null
succeeds "clone with the data of a stopped server" pgdev clone a with2 --with-data
refuses "clone over an instance" pgdev clone a a-b
refuses "clone of nothing" pgdev clone nosuch b
is "ports" "$(cat "$instances"/*/pgdev.conf | grep '^port=' | sort -u | wc -l)" 4

is "info: commit" "$(pgdev info a --json | python3 -I -c 'import json,sys; c=json.load(sys.stdin)["components"][1]; print(c["built_commit"], c["up_to_date"], c["source"])')" "$(git -C "$root/src" rev-parse HEAD) True $root/src"
is "info of the clone: commit" "$(pgdev info a-b --json | python3 -I -c 'import json,sys; c=json.load(sys.stdin); print(c["components"][1]["up_to_date"], c["status"])')" "True running"
echo 2 > "$root/src/code"
succeeds "info" pgdev info a
has "info: source changed" "NOT UP TO DATE"
succeeds "list" pgdev list --json
is "list" "$(echo "$out" | python3 -I -c 'import json,sys; print(*[i["name"] + ":" + i["status"] for i in json.load(sys.stdin)])')" "a:stopped a-b:running with:running with2:running"

# The copy does not need the original
is "the program of the original" "$("$instances/a/install/bin/app")" 42
succeeds "delete the original" pgdev delete a
is "the program of the copy" "$("$instances/a-b/install/bin/app" 2>&1)" 42
is "text files" "$(cat "$instances/a-b/install/paths.mk")" "prefix = $instances/a-b/install; other = $instances/a-x/install"
is "settings" "$(pgdev psql a-b -XAtc "select current_setting('work_mem'), current_setting('shared_preload_libraries'), current_setting('data_checksums')")" "5MB|auto_explain|on"
is "no data" "$(pgdev psql a-b -XAtc "select count(*) from pg_class where relname = 't'")" 0
is "data" "$(pgdev psql with -XAtc 'select x from t') $(pgdev psql with2 -XAtc 'select x from t')" "7 7"
succeeds "build in the copy" pgdev build a-b ext
has "build in the copy" "not configured in this instance yet"
has "build with the server running" "pgdev restart a-b"

# Tests
succeeds "test" pgdev test a-b ext --name first -- some args
is "directory and arguments" "$(cat "$instances/a-b/test-runs/first/where")" "$instances/a-b/test-runs/first some args"
has "test" "1 ok, 0 not ok"
is "server of the instance" "$(cat "$instances/a-b/test-runs/first/output.log")" "ok 1 - $(sed -n 's/^port=//p' "$instances/a-b/pgdev.conf")"
for i in 1 2 3 4 5; do pgdev test a-b ext --name "same$i" > "$root/same$i" 2>&1 & done; wait
is "tests at the same time" "$(cat "$root"/same? | grep -c '1 ok, 0 not ok')" 5
refuses "test with a name that is used" pgdev test a-b ext --name first
refuses "test that fails" pgdev test a-b ext -- fail
has "test that fails" "not ok 2 - broken"
echo 3 > "$root/src/code"
succeeds "test of an old build" pgdev test a-b ext
has "test of an old build" "changed since it was built"
refuses "component without tests" pgdev test a-b pg

# States
pgdev new empty pg > /dev/null
printf '#!/bin/sh\nexit 127\n' > "$instances/with/install/bin/postgres.new"; chmod +x "$instances/with/install/bin/postgres.new"
pgdev stop with > /dev/null; mv "$instances/with/install/bin/postgres.new" "$instances/with/install/bin/postgres"
succeeds "list of all states" pgdev list
is "list of all states" "$(echo "$out" | awk '/^(empty|with) /{print $2}' | tr '\n' ' ')" "not-built broken "
