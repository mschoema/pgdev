# Ports and clusters
refuses "init before the build" pgdev init nosuch
succeeds "create" pgdev create a pg -- --no-sync
port=$(sed -n 's/^port=//p' "$instances/a/pgdev.conf")
refuses "init of a cluster that exists" pgdev init a
has "init of a cluster that exists" reinit
pgdev new b pg > /dev/null; pgdev setup b > /dev/null 2>&1
pgdev new c pg > /dev/null; pgdev setup c > /dev/null 2>&1
pgdev init b -- --no-sync --data-checksums --username "o k" > /dev/null 2>&1 & pgdev init c -- --no-sync > /dev/null 2>&1 & wait
is "ports of instances made at the same time" "$(cat "$instances"/*/pgdev.conf | grep '^port=' | sort -u | wc -l)" 3
mv "$instances/a/pgdev.conf" "$root/saved.conf"
pgdev new d pg > /dev/null; pgdev setup d > /dev/null 2>&1; pgdev init d -- --no-sync > /dev/null 2>&1
if [ "$(sed -n 's/^port=//p' "$instances/d/pgdev.conf")" = "$port" ]; then fail "port of a server that runs was given away"; else pass; fi
mv "$root/saved.conf" "$instances/a/pgdev.conf"

# reinit keeps the port and the arguments of initdb
sum() { "$instances/$1/install/bin/pg_controldata" "$instances/$1/data" | sed -n 's/^Data page checksum version: *//p'; }
before=$(grep '^port=' "$instances/b/pgdev.conf")
succeeds "reinit" pgdev reinit b
is "port after reinit" "$(grep '^port=' "$instances/b/pgdev.conf")" "$before"
is "superuser after reinit" "$("$instances/b/install/bin/psql" -X -h localhost -p "${before#port=}" -U "o k" -d postgres -Atc 'select current_user')" "o k"
succeeds "reinit without the arguments" pgdev reinit b -- --no-sync --no-data-checksums
is "checksums after reinit --" "$(sum b)" 0
refuses "reinit without a name, not in a terminal" env PGDEV_INSTANCE=b bash "$repo/bin/pgdev.sh" reinit
# A PostgreSQL that does not run any more must not cost the data
mv "$instances/c/install/bin/postgres" "$root/postgres"
printf '#!/bin/sh\necho "error while loading shared libraries" >&2\nexit 127\n' > "$instances/c/install/bin/postgres"
chmod +x "$instances/c/install/bin/postgres"
refuses "reinit with a broken PostgreSQL" pgdev reinit c
has "reinit with a broken PostgreSQL" "shared libraries"
[ -f "$instances/c/data/PG_VERSION" ] && pass || fail "the data is gone"
succeeds "delete of a running instance" pgdev delete a b c d
