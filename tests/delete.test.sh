# Names: a bad one must not reach outside of the instance directory
succeeds "new" pgdev new one pg
succeeds "new" pgdev new two pg
for name in "" . .. ../two one/../two -x "a b"; do
	refuses "delete '$name'" pgdev delete "$name"
	refuses "new '$name'" pgdev new "$name" pg
done
refuses "delete without a name" pgdev delete
refuses "new with an unknown template" pgdev new three nosuch
has "new with an unknown template" "base_git"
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
