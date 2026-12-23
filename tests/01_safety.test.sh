# Names: a bad one must not reach outside of the instance directory
succeeds "new" pgdev new one pg
succeeds "new" pgdev new two pg
for name in "" . .. ../two one/../two -x "a b"; do
	refuses "delete '$name'" pgdev delete "$name"
	refuses "new '$name'" pgdev new "$name" pg
done
refuses "delete without a name" pgdev delete
refuses "delete of an unknown instance" pgdev delete one nosuch
is "instances after refused deletes" "$(echo $(ls "$instances"))" "one two"
succeeds "delete of two" pgdev delete one two
is "instances after delete" "$(ls "$instances")" ""

# Work in a checkout of an instance
git init -q -b master "$root/repo"
echo a > "$root/repo/file"; echo '*.o' > "$root/repo/.gitignore"
git -C "$root/repo" add -A; git -C "$root/repo" commit -q -m first
pgdev new w pg > /dev/null
for c in postgresql postgis; do
	mkdir -p "$instances/w/src"
	git -C "$root/repo" worktree add -q -b "pgdev/w-$c" "$instances/w/src/$c" master
done
touch "$instances/w/src/postgis/built.o"
echo changed > "$instances/w/src/postgis/file"
refuses "delete with a changed file" pgdev delete w
has "delete with a changed file" "src/postgis: 1 changed"
git -C "$instances/w/src/postgis" commit -q -a -m second
refuses "delete with a commit of its own" pgdev delete w
has "delete with a commit of its own" "src/postgis: 1 commits"
is "nothing was deleted" "$(cat "$instances/w/src/postgis/file")" changed
git -C "$root/repo" branch saved pgdev/w-postgis
succeeds "delete once the commit is saved" pgdev delete w
is "worktrees after delete" "$(git -C "$root/repo" worktree list | wc -l)" 1
is "branches after delete" "$(git -C "$root/repo" branch --list 'pgdev/*')" ""
pgdev new f pg > /dev/null; mkdir "$instances/f/src"
git -C "$root/repo" worktree add -q -b pgdev/f "$instances/f/src/postgresql" master
echo changed > "$instances/f/src/postgresql/file"
succeeds "delete --force" pgdev delete --force f

# Ports and clusters
refuses "init before the build" pgdev init nosuch
succeeds "create" pgdev create a pg
port=$(sed -n 's/^port=//p' "$instances/a/pgdev.conf")
refuses "init of a cluster that exists" pgdev init a
has "init of a cluster that exists" reinit
pgdev new b pg > /dev/null; pgdev setup b > /dev/null 2>&1
pgdev new c pg > /dev/null; pgdev setup c > /dev/null 2>&1
pgdev init b -- --data-checksums --username "o k" > /dev/null 2>&1 & pgdev init c > /dev/null 2>&1 & wait
is "ports of instances made at the same time" "$(cat "$instances"/*/pgdev.conf | grep '^port=' | sort -u | wc -l)" 3
mv "$instances/a/pgdev.conf" "$root/saved.conf"
pgdev new d pg > /dev/null; pgdev setup d > /dev/null 2>&1; pgdev init d > /dev/null 2>&1
if [ "$(sed -n 's/^port=//p' "$instances/d/pgdev.conf")" = "$port" ]; then fail "port of a server that runs was given away"; else pass; fi
mv "$root/saved.conf" "$instances/a/pgdev.conf"

# reinit keeps the port and the arguments of initdb
sum() { "$instances/$1/install/bin/pg_controldata" "$instances/$1/data" | sed -n 's/^Data page checksum version: *//p'; }
before=$(grep '^port=' "$instances/b/pgdev.conf")
succeeds "reinit" pgdev reinit b
is "port after reinit" "$(grep '^port=' "$instances/b/pgdev.conf")" "$before"
is "superuser after reinit" "$("$instances/b/install/bin/psql" -X -h localhost -p "${before#port=}" -U "o k" -d postgres -Atc 'select current_user')" "o k"
succeeds "reinit without the arguments" pgdev reinit b -- --no-data-checksums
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
