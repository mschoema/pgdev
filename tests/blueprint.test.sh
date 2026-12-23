# The functions of lib/blueprint.sh, with a local repository and file:// URLs
export PGDEV_LIB="$repo/lib/blueprint.sh" PGDEV_INSTANCE_DIR="$instances/x" PGDEV_SRC_DIR="$instances/x/src"
mkdir -p "$PGDEV_SRC_DIR"; touch "$PGDEV_INSTANCE_DIR/pgdev.manifest"
bp() { bash -c '. "$PGDEV_LIB"; '"$1"; }
src="$PGDEV_SRC_DIR/thing"
at() { git -C "$src" log -1 --format=%s; }

r="$root/thing"
git init -q -b master "$r"
for v in 1 2 3; do echo $v > "$r/file"; git -C "$r" add -A; git -C "$r" commit -q -m "v$v"; git -C "$r" tag "v$v"; done
get() { bp "get_git $1 $2 '$src' '${3-$r}' 'file://$r'"; }

succeeds "worktree" get worktree v2
is "worktree" "$(at) $(git -C "$src" branch --show-current)" "v2 pgdev/x"
succeeds "the same ref" get worktree v2
succeeds "a newer ref" get worktree v3
is "a newer ref" "$(at)" v3
succeeds "an older ref" get worktree v1
is "an older ref" "$(at) $(git -C "$src" branch --show-current)" "v1 pgdev/x"
git -C "$src" commit -q --allow-empty -m mine
succeeds "commits stay with the same ref" get worktree v1
is "commits stay with the same ref" "$(at)" mine
refuses "another ref with commits of its own" get worktree v2
is "another ref with commits of its own" "$(at)" mine
git -C "$src" reset -q --hard v1; echo changed > "$src/file"
refuses "another ref with changes" get worktree v2
is "another ref with changes" "$(cat "$src/file")" changed
git -C "$r" worktree remove --force "$src"

succeeds "clone when there is no repository" get worktree v2 /nowhere
is "clone when there is no repository" "$(at)" v2
succeeds "another ref in a clone" get clone v3 ""
is "another ref in a clone" "$(at)" v3
rm -rf "$src"

d="$root/releases"; mkdir -p "$d"
for v in 1.2 1.9 1.10; do mkdir "$d/thing-$v"; echo "$v" > "$d/thing-$v/version"; tar -czf "$d/thing-$v.tar.gz" -C "$d" "thing-$v"; (cd "$d" && md5sum "thing-$v.tar.gz" > "thing-$v.md5"); done
ls "$d" > "$d/index"
is "newest version" "$(bp "newest_version 1 'file://$d/index' thing-")" 1.10
refuses "no such series" bp "newest_version 7 'file://$d/index' thing-"
tarball() { bp "get_tarball $1 '$src' 'file://$d/thing-$1.tar.gz' 'file://$d/thing-${2-$1}.md5'"; }
refuses "wrong checksum" tarball 1.9 1.2
has "wrong checksum" checksum
[ -e "$src" ] && fail "a tree with a wrong checksum" || pass
succeeds "tarball" tarball 1.9
is "tarball" "$(cat "$src/version")" 1.9
succeeds "the same version" tarball 1.9
refuses "another version" tarball 1.10
has "another version" "Delete it"
rm "$PGDEV_INSTANCE_DIR/state/sources/thing"
refuses "a tree of an unknown version" tarball 1.9
echo "PACKAGE_VERSION='1.9'" > "$src/configure"
succeeds "a tree that says its version" tarball 1.9
refuses "a release that does not exist" bp "get_tarball 5 '$src-5' 'file://$d/none.tar.gz'"

m="$PGDEV_SRC_DIR/m"; mkdir "$m"; printf 'clean:\n\trm -f *.o\n' > "$m/Makefile"
options() { touch "$m/x.o"; bp "cd '$m'; clean_if_changed m '$1'" > /dev/null; ls "$m" | grep -c '\.o$'; }
is "objects of unknown options" "$(options -O2)" 0
is "the same options" "$(options -O2)" 1
is "other options" "$(options -O0)" 0

bp "require_preload a; require_preload b"; bp "require_preload a"
is "preload" "$(paste -sd' ' "$PGDEV_INSTANCE_DIR/pgdev.manifest")" "requires_preload=a requires_preload=b"

# Every template lists components that exist, and gives settings that they use
for t in "$repo"/templates/*/; do
	files=$(for c in $(cat "$t/pgdev.components"); do ls "$repo/blueprints/$c".*.sh; done)
	is "$(basename "$t"): components" "$(echo "$files" | grep -c build)" "$(wc -l < "$t/pgdev.components")"
	for v in $(sed -n 's/^\([A-Z0-9_]*\)=.*/\1/p' "$t/pgdev.env"); do
		cat $files | grep -q "\${$v:-" && pass || fail "$(basename "$t"): no script uses $v"
	done
done
