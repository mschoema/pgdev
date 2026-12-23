# Functions for blueprint scripts, which load them with: . "$PGDEV_LIB"
#
# pgdev gives a script these variables:
#   PGDEV_INSTANCE_DIR   the directory of the instance
#   PGDEV_INSTALL_DIR    where to install; its bin is first on the PATH
#   PGDEV_SRC_DIR        for source trees
#   PGDEV_JOBS           how many jobs to run at the same time
#   PGDEV_TEST_DIR       for a test script: its directory, which it starts in
# and the settings of pgdev.env. A script reads a setting as ${NAME:-default}:
# this is how pgdev knows that it is one, and saves it when the user gives it.

set -eo pipefail

# What pgdev remembers about a source tree, outside of it
notes_dir="$PGDEV_INSTANCE_DIR/state/sources"

fail() {
	echo "error: $1" >&2
	exit 1
}

# Ends the script if the value of a setting is not one of the choices: with
# PG_WITH_OPENSSL=true, a test for yes would just leave OpenSSL out.
# Usage: check_choice <NAME> <value> <choice>...
check_choice() {
	local name=$1 value=$2 choice
	shift 2
	for choice in "$@"; do
		[ "$value" != "$choice" ] || return 0
	done
	fail "$name is '$value'. It can be: $*"
}

# Tells pgdev where the source of the component is, for 'pgdev info'.
report_source() {
	if [ -n "${PGDEV_REPORT-}" ]; then echo "source=$1" >> "$PGDEV_REPORT"; fi
}

# Asks for a library in shared_preload_libraries.
require_preload() {
	local manifest="$PGDEV_INSTANCE_DIR/pgdev.manifest"
	if ! grep -qx "requires_preload=$1" "$manifest" 2> /dev/null; then
		echo "requires_preload=$1" >> "$manifest"
	fi
}

# Usage: download <url> <file>, or - for the output
download() {
	if command -v curl > /dev/null; then
		curl -fsSL -o "$2" "$1"
	else
		wget -q -O "$2" "$1"
	fi
}

# Prints the newest release of a series: 18.7 for 18.
# Usage: newest_version <version> <url of the list> <text before it>
newest_version() {
	local newest
	newest=$(download "$2" - | grep -oE "$3$1\.[0-9]+" | sed "s/^$3//" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1 || true)
	[ -n "$newest" ] || fail "Found no release of $1 at $2"
	echo "$newest"
}

# Prints the version of the release in a source tree, if it is known: what
# get_tarball noted, or for a tree from before it did, what its configure says.
# Usage: tree_version <directory>
tree_version() {
	if [ -f "$notes_dir/$(basename "$1")" ]; then
		cat "$notes_dir/$(basename "$1")"
	elif [ -f "$1/configure" ]; then
		sed -n "s/^PACKAGE_VERSION='\\([0-9].*\\)'$/\\1/p" "$1/configure" | head -n 1
	fi
}

# Gets a source release, unless the tree has that version already. A tree of
# another version is left alone, since it may have been changed.
# Usage: get_tarball <version> <directory> <url> [<url of the md5>]
get_tarball() {
	local version=$1 dir=$2 url=$3 md5=${4-} name present file
	name=$(basename "$dir")
	if [ -d "$dir" ]; then
		present=$(tree_version "$dir")
		if [ "$present" != "$version" ]; then
			fail "$dir has version ${present:-(unknown)}, not $version. Delete it to get the other one."
		fi
		return 0
	fi
	file="$PGDEV_SRC_DIR/$(basename "$url")"
	echo "Downloading $url"
	download "$url" "$file"
	if [ -n "$md5" ]; then
		local wanted got
		wanted=$(download "$md5" - | cut -d' ' -f1)
		got=$({ md5sum "$file" 2> /dev/null || md5 -q "$file"; } | cut -d' ' -f1)
		[ "$wanted" = "$got" ] || fail "The checksum of $file is $got, not $wanted."
	fi
	mkdir -p "$dir.new" "$notes_dir"
	tar -xzf "$file" --strip-components=1 -C "$dir.new"
	mv "$dir.new" "$dir"
	rm "$file"
	echo "$version" > "$notes_dir/$name"
}

# Gets a git source: a worktree of a local repository on a branch of its own,
# pgdev/<instance>, or a clone. If the ref in the settings has changed, the tree
# goes there, but never when that would lose work.
# Usage: get_git <worktree|clone> <ref> <directory> <repository> <url> [clone options]
get_git() {
	local method=$1 ref=$2 dir=$3 repo=$4 url=$5 name branch present commit
	shift 5
	name=$(basename "$dir")
	branch="pgdev/$(basename "$PGDEV_INSTANCE_DIR")"
	mkdir -p "$notes_dir"

	if [ ! -d "$dir" ]; then
		if [ "$method" = worktree ] && [ ! -d "$repo" ]; then
			echo "There is no repository $repo: cloning $url"
			method=clone
		fi
		if [ "$method" = worktree ]; then
			echo "Creating a worktree of $repo at $ref (branch $branch)"
			git -C "$repo" worktree add -b "$branch" "$dir" "$ref"
			# A branch that follows a remote one: ours follows the same
			local remote merge
			remote=$(git -C "$repo" config --get "branch.$ref.remote" || true)
			merge=$(git -C "$repo" config --get "branch.$ref.merge" || true)
			if [ -n "$remote" ] && [ -n "$merge" ]; then
				git -C "$dir" branch --set-upstream-to="$remote/${merge#refs/heads/}"
			fi
		else
			echo "Cloning $url at $ref"
			git clone "$@" --branch "$ref" "$url" "$dir"
		fi
		echo "$ref" > "$notes_dir/$name"
		return 0
	fi

	present=$(cat "$notes_dir/$name" 2> /dev/null || true)
	[ "$present" != "$ref" ] || return 0
	commit=$(git -C "$dir" rev-parse --verify --quiet "$ref^{commit}" || true)
	if [ -z "$commit" ]; then
		git -C "$dir" fetch origin "$ref"
		commit=$(git -C "$dir" rev-parse FETCH_HEAD)
	fi
	if [ "$(git -C "$dir" rev-parse HEAD)" != "$commit" ]; then
		if [ -n "$(git -C "$dir" status --porcelain --untracked-files=no)" ] ||
			[ "$(git -C "$dir" rev-list --count HEAD --not --exclude="$branch" --branches --remotes --tags)" -gt 0 ]; then
			fail "$dir has work of its own, so it stays where it is, not at $ref. Move it with git, or undo the setting."
		fi
		echo "Moving $dir from ${present:-its commit} to $ref"
		if [ "$(git -C "$dir" symbolic-ref --quiet --short HEAD || true)" = "$branch" ]; then
			git -C "$dir" reset -q --hard "$commit"
		else
			git -C "$dir" checkout -q --detach "$commit"
		fi
	fi
	echo "$ref" > "$notes_dir/$name"
}

# For a clean script: succeeds if there is something to clean in the directory.
# If it is not there, a build script of the instance itself may build elsewhere.
# Usage: has_build <directory>
has_build() {
	[ ! -e "$1" ] || return 0
	if [ "${PGDEV_OWN_BUILD-}" = yes ]; then
		fail "There is no $1. The instance has a build script of its own, so it needs its own clean script too."
	fi
	echo "Nothing to clean: there is no $1"
	return 1
}

# Removes what was compiled with other options, or with options that are not
# known, as 'make' does not notice.
# Usage: clean_if_changed <name> <options>, in the directory of the Makefile
clean_if_changed() {
	local file="$notes_dir/$1.options"
	mkdir -p "$notes_dir"
	if [ "$(cat "$file" 2> /dev/null)" != "$2" ] && [ -n "$(find . -name '*.o' -print -quit)" ]; then
		echo "The options have changed: cleaning"
		make -s clean > /dev/null
	fi
	echo "$2" > "$file"
}

# Lets ccache use what was compiled in the directory of another instance. The
# debug information then names that directory, so not for a debug build.
share_ccache() {
	export CCACHE_NOHASHDIR=1
}

# Gets the source of MobilityDB: a directory of the user, or a release. Sets
# mobilitydb_src. Several components need it: H3, pgPointCloud and MobilityDB.
# Usage: get_mobilitydb "${MOBILITYDB_SRC:-}" "${MOBILITYDB_VERSION:-1.3.3}"
get_mobilitydb() {
	mobilitydb_src=$1
	if [ -n "$mobilitydb_src" ]; then
		[ -d "$mobilitydb_src" ] || fail "MOBILITYDB_SRC: there is no directory $mobilitydb_src"
	elif [ -d "$HOME/git/mobilitydb" ]; then
		mobilitydb_src="$HOME/git/mobilitydb"
	else
		mobilitydb_src="$PGDEV_SRC_DIR/mobilitydb"
		get_tarball "$2" "$mobilitydb_src" "https://github.com/MobilityDB/MobilityDB/archive/refs/tags/v$2.tar.gz"
	fi
}
