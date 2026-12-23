# build --clean, with components that compile only what is not there
b="$PGDEV_ROOT/blueprints"; t="$PGDEV_ROOT/templates/c"; mkdir -p "$b" "$t"
echo 'echo configured' > "$b/lib.configure.sh"
echo 'cd "$PGDEV_SRC_DIR"; mkdir -p lib; [ -f lib/o ] || { date +%N > lib/o; echo compiled; }' > "$b/lib.build.sh"
echo '. "$PGDEV_LIB"; if has_build "$PGDEV_SRC_DIR/lib"; then rm "$PGDEV_SRC_DIR/lib/o"; fi' > "$b/lib.clean.sh"
echo 'echo built app' > "$b/app.build.sh"; echo 'echo cleaned app' > "$b/app.clean.sh"
printf 'lib\napp\n' > "$t/pgdev.components"; touch "$t/pgdev.env"
i="$instances/i"; compiled() { grep -c compiled "$i/logs/lib.build.log"; }

pgdev new i c > /dev/null
succeeds "clean before there is a build" pgdev build i --clean
succeeds "build" pgdev build i
is "nothing is compiled again" "$(compiled)" 0
succeeds "clean" pgdev build i --clean
is "all is compiled again" "$(compiled)" 1
is "each is cleaned, configured and built" "$(echo "$out" | sed -n 's/.*INFO\] \([A-Z][a-z]*\) \([a-z]*\): done.*/\1 \2/p' | paste -sd, -)" "Cleaning lib,Configuring lib,Building lib,Cleaning app,Building app"
succeeds "build after a clean one" pgdev build i
lacks "build after a clean one" Configuring
succeeds "clean of one component" pgdev build i app --clean
lacks "clean of one component" "Cleaning lib"
succeeds "clean of a component twice" pgdev build i app --clean
has "clean of a component twice" "Cleaning app"
refuses "configure --clean" pgdev configure i --clean

# A build that was stopped after it was cleaned is configured when it goes on
echo 'exit 1' > "$i/lib.configure.sh"
refuses "a clean build that fails" pgdev build i --clean
rm "$i/lib.configure.sh"
succeeds "it goes on" pgdev build i
has "it goes on" "Configuring lib"

# A build script of the instance, which the shared clean script does not know
echo 'mkdir -p "$PGDEV_INSTANCE_DIR/elsewhere"' > "$i/lib.build.sh"; rm -r "$i/src/lib"
refuses "clean of an own build" pgdev build i --clean
has "clean of an own build" "needs its own clean script"
echo 'rm -r "$PGDEV_INSTANCE_DIR/elsewhere"' > "$i/lib.clean.sh"; mkdir "$i/elsewhere"
succeeds "an own clean script" pgdev build i --clean
rm "$b/app.clean.sh"
refuses "no clean script" pgdev build i --clean
has "no clean script" "no clean script for 'app'"
lacks "it stops before it cleans anything" Cleaning

mkdir -p "$i/install/bin"; printf '#!/bin/sh\nexit 127\n' > "$i/install/bin/postgres"; chmod +x "$i/install/bin/postgres"
succeeds "list" pgdev list
has "list says how to repair" "--clean"
