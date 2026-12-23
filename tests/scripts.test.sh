# Scripts that instances share, and those an instance has of its own
b="$PGDEV_ROOT/blueprints"; t="$PGDEV_ROOT/templates/two"; mkdir -p "$b" "$t"
for c in one two; do
	printf '#!/bin/bash\necho "shared %s ${%s_MODE:-none}"\n' $c "$(echo $c | tr a-z A-Z)" > "$b/$c.configure.sh"
	printf '#!/bin/bash\necho "built %s"\n' $c > "$b/$c.build.sh"
done
printf '# The order counts\ntwo\n\none   # last\n' > "$t/pgdev.components"
i="$instances/i"
log() { cat "$i/logs/$1.log"; }
built() { echo "$out" | sed -n 's/.*\(Building\|Configuring\) \([a-z]*\):.*/\1 \2/p' | paste -sd, -; }

ONE_MODE=fast succeeds "new" pgdev new i two
is "no scripts in the instance" "$(ls "$i"/*.sh 2> /dev/null)" ""
is "a setting of a shared script" "$(grep -c 'ONE_MODE:-fast' "$i/pgdev.env")" 1
succeeds "build of all" pgdev setup i
is "the order of the list" "$(built)" "Configuring two,Building two,Configuring one,Building one"
is "the shared script" "$(log one.configure)" "shared one fast"
pgdev new other two > /dev/null; pgdev setup other > /dev/null

# A change of the shared script reaches the instance, once
echo 'echo "second line"' >> "$b/one.configure.sh"
succeeds "build after the shared script changed" pgdev build i one
has "build after the shared script changed" "its script changed"
is "the new shared script" "$(log one.configure)" "shared one fast
second line"
succeeds "build again" pgdev build i one
lacks "build again" Configuring

# A script of its own
refuses "own without saying which" pgdev scripts i one --own
succeeds "own" pgdev scripts i one configure --own
refuses "own twice" pgdev scripts i one configure --own
echo 'echo own' > "$i/one.configure.sh"
succeeds "build with an own script" pgdev build i one
is "the own script" "$(log one.configure)" own
is "the shared one is as it was" "$(wc -l < "$b/one.configure.sh")" 3
succeeds "scripts" pgdev scripts i
is "scripts" "$(echo "$out" | awk '{print $1, $2, $4}' | paste -sd, -)" "two configure shared,two build shared,one configure own,one build shared"
is "info: own scripts" "$(pgdev info i --json | python3 -I -c 'import json,sys; print([c["own_scripts"] for c in json.load(sys.stdin)["components"]])')" "[[], ['configure']]"
succeeds "clone" bash -c "mkdir -p '$i/install'; cp -a --reflink=auto '$PGDEV_TEST_PG/.' '$i/install/'; bash '$repo/bin/pgdev.sh' clone i copy"
is "the scripts of a clone" "$(pgdev scripts copy | awk '{print $1, $2, $4}' | paste -sd, -)" "two configure shared,two build shared,one configure own,one build shared"
succeeds "back to the shared one" pgdev scripts i one --shared
is "the own one is kept" "$(cat "$i/one.configure.sh.old")" "echo own"
succeeds "build with the shared one" pgdev build i one
is "build with the shared one" "$(log one.configure | head -1)" "shared one fast"

# A component that is added later
for s in configure build; do sed 's/one/three/' "$b/one.$s.sh" > "$b/three.$s.sh"; done
echo three >> "$i/pgdev.components"
succeeds "build of an added component" pgdev build i three
is "build of an added component" "$(built)" "Configuring three,Building three"
rm "$b"/three.*

# Numbered scripts of an older instance, copied to a new one
n="$instances/n"; pgdev new n two > /dev/null
cp "$b/two.build.sh" "$n/01_two.build.sh"; echo 'echo between' > "$n/01b_between.build.sh"; cp "$b/one.build.sh" "$n/02_one.build.sh"
is "the numbers give the order" "$(pgdev scripts n | awk '$2 == "build" {print $1}' | paste -sd, -)" "two,between,one"
rm "$n/01_two.build.sh"
is "the list gives the order" "$(pgdev scripts n | awk '$2 == "build" {print $1}' | paste -sd, -)" "two,one,between"

# An instance of before: numbered scripts, no list
o="$instances/old"; mkdir -p "$o"; touch "$o/pgdev.env"
cp "$b/one.configure.sh" "$o/02b_one.configure.sh"; cp "$b/one.build.sh" "$o/02b_one.build.sh"
cp "$b/two.build.sh" "$o/02_two.build.sh"; echo 'echo "own two"' > "$o/02_two.configure.sh"
printf 'echo "built mine"\n' > "$o/10_mine.build.sh"
succeeds "build of an old instance" pgdev build old
is "the order of the numbers" "$(built)" "Building two,Building one,Building mine"
succeeds "a script by its file name" pgdev build old 02b_one.build.sh
succeeds "all shared" pgdev scripts old --shared
is "the list" "$(paste -sd, "$o/pgdev.components")" "two,one,mine"
is "what is left" "$(cd "$o" && ls *.sh* | paste -sd, -)" "02_two.configure.sh.old,10_mine.build.sh"
succeeds "build of the converted instance" pgdev build old
is "the order stays, with the shared scripts" "$(built)" "Configuring two,Building two,Configuring one,Building one,Building mine"
echo three >> "$o/pgdev.components"
refuses "a component without scripts" pgdev build old one
has "a component without scripts" "no scripts for 'three'"
