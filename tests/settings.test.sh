# Settings that do nothing, wrong values, and the list of settings
b="$PGDEV_ROOT/blueprints"; t="$PGDEV_ROOT/templates/s"; mkdir -p "$b" "$t"
cat > "$b/ext.configure.sh" <<'EOS'
#!/bin/bash
# An extension. Settings:
#   EXT_SOURCE   where it comes from,
#                in two lines
#   EXT_MODE     fast or slow
. "$PGDEV_LIB"
check_choice EXT_MODE "${EXT_MODE:-fast}" fast slow
echo "${EXT_SOURCE:-$HOME/src} ${EXT_FLAGS:--O2} $EXT_PLAIN"
EOS
echo 'EXT_FLAGS="${EXT_FLAGS:--O3 -g}"' > "$t/pgdev.env"; echo ext > "$t/pgdev.components"

succeeds "new" pgdev new i s
lacks "no warning without a reason" WARNING
EXT_MOED=slow succeeds "a typo" pgdev build i
has "a typo" "EXT_MOED is not a setting. Is it EXT_MODE?"
is "a typo is not saved" "$(grep -c MOED "$instances/i/pgdev.env")" 0
EXT_NOTHING_LIKE_IT=1 succeeds "an unknown one" pgdev build i
has "an unknown one" "EXT_NOTHING_LIKE_IT is not a setting. See"
PG_BUILD_TPYE=debug succeeds "a typo in one of another component" pgdev build i
has "a typo in one of another component" "Is it PG_BUILD_TYPE?"
PG_VERSION=17 succeeds "one of a component that is not there" pgdev build i
has "one of a component that is not there" "PG_VERSION does nothing here"
PG_CONFIG=x PG_COLOR=auto PG_TEST_EXTRA=ssl EXT_PLAIN=1 OTHER_THING=2 succeeds "others" pgdev build i
lacks "variables that are no settings" WARNING
echo 'EXT_MDOE="${EXT_MDOE:-slow}"' >> "$instances/i/pgdev.env"
succeeds "a typo in the file" pgdev build i
has "a typo in the file" "Is it EXT_MODE?"
is "one warning" "$(echo "$out" | grep -c WARNING)" 1
sed -i '$d' "$instances/i/pgdev.env"
out=$(EXT_MOED=slow pgdev create j s 2>&1)   # which stops at initdb: there is no PostgreSQL
is "create warns once" "$(echo "$out" | grep -c WARNING)" 1

EXT_MODE=Fast refuses "a wrong value" pgdev build i
has "a wrong value" "EXT_MODE is 'Fast'. It can be: fast slow"
EXT_MODE=slow succeeds "a right value" pgdev build i
succeeds "settings" pgdev settings i
is "settings" "$(echo "$out" | sed 's/  */ /g')" "ext
 EXT_SOURCE (~/src) where it comes from, in two lines
 EXT_MODE slow fast or slow
 EXT_FLAGS -O3 -g"
succeeds "settings of a template" pgdev settings --template s ext
has "settings of a template" "(fast)"
refuses "settings of an unknown template" pgdev settings --template nosuch
