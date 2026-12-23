# Build settings, component names, logs and the state of the components
git init -q -b master "$root/src1"; echo 1 > "$root/src1/code"; git -C "$root/src1" add -A; git -C "$root/src1" commit -q -m first
git clone -q "$root/src1" "$root/src2"
t="$PGDEV_ROOT/templates/ext"; mkdir "$t"
cat > "$t/02_ext.configure.sh" <<'EOS'
#!/bin/bash
echo "configured with ${EXT_SRC:-$HOME/none} and $EXT_MODE"
echo "source=$EXT_SRC" >> "$PGDEV_REPORT"
EOS
cat > "$t/02_ext.build.sh" <<'EOS'
#!/bin/bash
[ "${EXT_FAIL-}" != yes ] || { echo "x.c:3:1: error: no such thing"; exit 2; }
echo "building with -j$PGDEV_JOBS PGPORT=${PGPORT-unset}"; echo "x.c:1:1: warning: careful"
EOS
cp "$t/02_ext.configure.sh" "$t/02b_other.configure.sh"; cp "$t/02_ext.build.sh" "$t/02b_other.build.sh"
printf '%s\n' "# A comment that stays" 'EXT_MODE="${EXT_MODE:-$HOME/fast}"   # and this' 'PLAIN=1' > "$t/pgdev.env"
env="$instances/e/pgdev.env"

EXT_SRC="$root/src1" succeeds "new with a setting" pgdev new e ext
has "new says what it saves" "EXT_SRC=$root/src1"
is "comments stay" "$(grep -c 'that stays\|# and this' "$env")" 2
PGPORT=77 succeeds "setup" pgdev setup e
is "log" "$(cat "$instances/e/logs/ext.build.log")" "building with -j$(nproc) PGPORT=unset
x.c:1:1: warning: careful"
has "warnings" "1 warnings"
lacks "output only in the log" "careful"
is "order" "$(echo "$out" | sed -n 's/.*\(Building [a-z]*\):.*/\1/p' | tr '\n' ' ')" "Building ext Building other "
for name in ext 02_ext 02_ext.build.sh; do succeeds "build $name" pgdev build e "$name" -j 3; done
lacks "build does not configure again" Configuring
is "jobs" "$(grep -c -- -j3 "$instances/e/logs/ext.build.log")" 1
refuses "unknown component" pgdev build e nothing
has "unknown component" "It has: ext other"
succeeds "verbose" pgdev build e ext -v
has "verbose" careful
is "build of all" "$(pgdev build e | grep -c 'Building.*done')" 2

# A setting is saved by every command, and used
EXT_SRC="$root/src2" succeeds "build with another source" pgdev build e ext
has "build with another source configures" "Configuring ext"
has "build with another source" "now $root/src2. It was $root/src1"
succeeds "configure later" pgdev configure e ext
is "the source is remembered" "$(sed -n 's/^configured with \(.*\) and.*/\1/p' "$instances/e/logs/ext.configure.log")" "$root/src2"
sed -i 's|fast|slow|' "$env"
succeeds "build after an edit of pgdev.env" pgdev build e ext
has "build after an edit of pgdev.env" "settings changed"
for value in 'a"b $(echo no) `no` \x }y' "it's" "it's {x}" "x=y&z"; do
	EXT_MODE=$value pgdev configure e ext > /dev/null 2>&1
	is "setting $value" "$(unset EXT_MODE; . "$env"; echo "$EXT_MODE")" "$value"
done
EXT_MODE="" pgdev configure e ext > /dev/null 2>&1
is "an empty setting changes nothing" "$(unset EXT_MODE; . "$env"; echo "$EXT_MODE")" "x=y&z"

EXT_FAIL=yes refuses "a build that fails" pgdev build e ext
has "a build that fails shows the error" "error: no such thing"
has "a build that fails shows the log" "logs/ext.build.log"
sed -i '/EXT_FAIL/d' "$env"

is "commit that was built" "$(sed -n 's/^built_commit=//p' "$instances/e/state/ext")" "$(git -C "$root/src2" rev-parse HEAD)"

# Scripts without a state, as in instances of before
rm -r "$instances/e/state"
git clone -q "$root/src2" "$instances/e/src/ext"
succeeds "build without a state" pgdev build e ext
lacks "build without a state" Configuring
is "the commit is kept from then on" "$(sed -n 's/^built_commit=//p' "$instances/e/state/ext")" "$(git -C "$root/src2" rev-parse HEAD 2> /dev/null)"
EXT_SRC="$root/src1" succeeds "build without a state, other source" pgdev build e ext
has "build without a state, other source" Configuring

sleep 30 & echo $! > "$instances/e/.lock"
refuses "two builds at once" pgdev build e ext
kill $!; wait $! 2> /dev/null
succeeds "a lock that was left" pgdev build e ext
[ -e "$instances/e/.lock" ] && fail "the lock stays" || pass
