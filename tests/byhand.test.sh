# What is installed without 'pgdev build'
b="$PGDEV_ROOT/blueprints"; t="$PGDEV_ROOT/templates/h"; mkdir -p "$b" "$t"
for c in one two; do
	git init -q -b master "$root/$c"; echo 1 > "$root/$c/code"; git -C "$root/$c" add -A; git -C "$root/$c" commit -q -m first
	echo "echo \"source=$root/$c\" >> \"\$PGDEV_REPORT\"" > "$b/$c.configure.sh"
	echo "mkdir -p \"\$PGDEV_INSTALL_DIR/lib\"; cp '$root/$c/code' \"\$PGDEV_INSTALL_DIR/lib/$c.so\"" > "$b/$c.build.sh"
	echo 'echo ok 1 - x' > "$b/$c.test.sh"
done
echo 'cp /dev/null "$PGDEV_INSTALL_DIR/shared"' | tee -a "$b/one.build.sh" >> "$b/two.build.sh"
echo '[ -z "${PART-}" ]' >> "$b/one.build.sh"
printf 'pg\none\ntwo\n' > "$t/pgdev.components"; touch "$t/pgdev.env"
cp "$template/01_pg.build.sh" "$b/pg.build.sh"
i="$instances/i"
state() { pgdev info "$1" --json | python3 -I -c 'import json,sys
print(*[c["name"] + ":" + str(c["installed_by_hand"]) + ":" + str(c["up_to_date"]) for c in json.load(sys.stdin)["components"] if c["name"] != "pg"])'; }

pgdev new i h > /dev/null; succeeds "build" pgdev setup i
is "after a build" "$(state i)" "one:False:True two:False:True"
is "a file of two builds is of the last one" "$(grep -c shared "$i/state/files/one" "$i/state/files/two" | sed 's/.*://' | paste -sd, -)" "0,1"

echo other > "$i/install/lib/mine.so"
is "a file that pgdev did not install" "$(state i)" "one:False:True two:False:True"
touch -d '2020-01-01' "$root/old.so"; cp -p "$root/old.so" "$i/install/lib/one.so"
is "an older file over that of one" "$(state i)" "one:True:None two:False:True"
succeeds "info" pgdev info i
has "info" "INSTALLED BY HAND since then: 1 files, such as lib/one.so"
succeeds "test" pgdev test i one
has "test" "installed by hand after its last build"
succeeds "build of the other" pgdev build i two
is "it stays unknown after a build of the other" "$(state i)" "one:True:None two:False:True"
succeeds "clone" pgdev clone i c
is "the copy does not know either" "$(state c)" "one:None:None two:False:True"
echo 1 > "$instances/c/install/lib/two.so"
is "by hand in the copy" "$(state c)" "one:None:None two:True:None"
succeeds "build" pgdev build i one
is "a build makes it known" "$(state i)" "one:False:True two:False:True"

# cmake installs only what differs, but lists the rest
rm "$i/state/files/one"; f="$i/install/lib/one.so"
printf 'echo "-- Up-to-date: %s"\n' "$f" > "$i/one.build.sh"
succeeds "a build that installs nothing new" pgdev build i one
is "the files are known" "$(cat "$i/state/files/one")" lib/one.so
rm "$i/one.build.sh"

# A build that fails after it installed something
PART=yes refuses "a build that fails half way" pgdev build i one
is "no commit is claimed" "$(pgdev info i --json | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["components"][1]["built_commit"])')" None
succeeds "info after it" pgdev info i
lacks "it is not called by hand" "INSTALLED BY HAND"
