#!/bin/bash
# Installs pgdev from this checkout, by links to it: an update is a 'git pull'.
#
#   ~/pgdev/.core          this checkout
#   ~/.local/bin/pgdev     the command, for every shell and program
#
# Usage: ./install.sh [--force]
#   --force    replace links that point to another checkout
set -eu

repo=$(cd "$(dirname "$0")" && pwd)
root="${PGDEV_ROOT:-$HOME/pgdev}"
bin="${PGDEV_BIN_DIR:-$HOME/.local/bin}"
force=no
for arg in "$@"; do
	case "$arg" in
		--force) force=yes ;;
		*) sed -n '2,/^set/s/^# \{0,1\}//p' "$0"; exit 1 ;;
	esac
done

# link <target> <link>: never replaces a file, nor another link without --force
link() {
	if [ -L "$2" ]; then
		[ "$(readlink "$2")" != "$1" ] || { echo "$2: already there"; return 0; }
		if [ "$force" = no ]; then
			echo "$2 points to $(readlink "$2"). Use --force to replace it." >&2
			exit 1
		fi
		rm "$2"
	elif [ -e "$2" ]; then
		echo "$2 exists and is not a link: remove it first." >&2
		exit 1
	fi
	mkdir -p "$(dirname "$2")"
	ln -s "$1" "$2"
	echo "$2 -> $1"
}

mkdir -p "$root/instances"
link "$repo" "$root/.core"
link "$root/.core/bin/pgdev.sh" "$bin/pgdev"

case ":$PATH:" in
	*":$bin:"*) ;;
	*) echo "Note: $bin is not on your PATH." ;;
esac
echo "Done. Try: pgdev help"
