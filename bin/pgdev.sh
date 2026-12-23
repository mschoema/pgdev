#!/bin/bash

# --- Boilerplate and Error Handling ---
# Exit immediately if a command exits with a non-zero status.
set -e
# Treat unset variables as an error when substituting.
set -u
# Pipelines return the exit status of the last command to exit with a
# non-zero status, or zero if all commands exit successfully.
set -o pipefail

# --- Global Constants ---
# Define the root directory for all pgdev operations.
# The user's instances and the tool's core files live here.
PGDEV_ROOT="${PGDEV_ROOT:-$HOME/pgdev}"
# The tool's own files are next to this script, which links may lead to.
script=${BASH_SOURCE[0]}
while [ -L "$script" ]; do
	link=$(readlink "$script")
	case "$link" in
		/*) script=$link ;;
		*) script=$(dirname "$script")/$link ;;
	esac
done
CORE_DIR=$(cd -P "$(dirname "$script")/.." && pwd)
# Define the path where user-generated instances are stored.
INSTANCES_DIR="$PGDEV_ROOT/instances"

# --- Helper Functions ---
# These functions handle common tasks used by multiple commands.

# Usage: msg_info "This is an info message."
# Colors are for terminals: a log file or a program reading the output gets
# plain text.
msg_info() {
	if [ -t 1 ] && [ -z "${NO_COLOR-}" ]; then
		printf '\033[0;32m[INFO]\033[0m %s\n' "$1"
	else
		printf '[INFO] %s\n' "$1"
	fi
}
# Usage: msg_error "This is an error message."
msg_error() {
	if [ -t 2 ] && [ -z "${NO_COLOR-}" ]; then
		printf '\033[0;31m[ERROR]\033[0m %s\n' "$1" >&2
	else
		printf '[ERROR] %s\n' "$1" >&2
	fi
}
# Usage: msg_warning "This is a warning."
msg_warning() {
	if [ -t 2 ] && [ -z "${NO_COLOR-}" ]; then
		printf '\033[0;33m[WARNING]\033[0m %s\n' "$1" >&2
	else
		printf '[WARNING] %s\n' "$1" >&2
	fi
}
# Prints an error message and ends the command.
die() {
	msg_error "$1"
	exit 1
}

# An instance name becomes a directory that 'delete' removes, so an empty name,
# '.' or one with a slash must never get through.
check_instance_name() {
	if [[ ! "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
		msg_error "'$1' is not a valid instance name (letters, digits, '.', '_' and '-')."
		return 1
	fi
}

# A function to check if an instance exists and is valid.
# Usage: check_instance_exists "my-instance"
check_instance_exists() {
	local instance_name=$1
	check_instance_name "$instance_name" || return 1
	if [ ! -d "$INSTANCES_DIR/$instance_name" ]; then
		msg_error "Instance '$instance_name' not found. See 'pgdev list'."
		return 1
	fi
}

# Gets the target instance name from the argument or the active environment.
# Fails with an error message if no instance can be determined.
get_instance_name() {
	local instance_name="${1:-${PGDEV_INSTANCE-}}"

	# If we don't have a name, then it's an error.
	if [[ -z "$instance_name" ]]; then
		msg_error "No instance specified and no environment is active."
		return 1
	fi

	# If we got a name, check that it is valid.
	check_instance_exists "$instance_name" || return 1

	# Print the name for command substitution.
	echo "$instance_name"
}

# Reads a specific key from an instance's pgdev.conf file.
# Usage: port=$(get_instance_config "my-instance" "port")
get_instance_config() {
	local config_file="$INSTANCES_DIR/$1/pgdev.conf"

	if [ ! -f "$config_file" ]; then
		msg_error "Instance '$1' has no cluster yet. Create it with 'pgdev init $1'."
		return 1
	fi
	sed -n "s/^$2=//p" "$config_file" | head -n 1
}

# Writes the port, the version and the initdb arguments of an instance.
write_instance_config() {
	local instance_dir=$1 port=$2 initdb_args=$3
	{
		echo "port=$port"
		echo "version=$("$instance_dir/install/bin/pg_config" --version)"
		echo "initdb_args=$initdb_args"
	} > "$instance_dir/pgdev.conf"
}

# Succeeds if a server listens on the port, one of pgdev or any other.
port_is_busy() {
	[ -S "/tmp/.s.PGSQL.$1" ] || (exec 3<> "/dev/tcp/127.0.0.1/$1") 2> /dev/null
}

# Finds the next available TCP port, starting from 5432 (or PGDEV_FIRST_PORT):
# one that no instance has, running or not, and that no other server uses now.
find_available_port() {
	local used_ports port=${PGDEV_FIRST_PORT:-5432}
	used_ports=$(cat "$INSTANCES_DIR"/*/pgdev.conf 2> /dev/null | sed -n 's/^port=//p' || true)
	while grep -q -x "$port" <<< "$used_ports" || port_is_busy "$port"; do
		port=$((port + 1))
	done
	echo "$port"
}

# Gives an instance a port and writes its pgdev.conf. The lock keeps instances
# that are created at the same time from getting the same port.
reserve_port() {
	local instance_dir=$1 initdb_args=$2
	local lock="$PGDEV_ROOT/.port.lock" tries=0
	until mkdir "$lock" 2> /dev/null; do
		tries=$((tries + 1))
		# Held for milliseconds, so an old lock is one of a command that was killed
		[ "$tries" -lt 100 ] || break
		sleep 0.1
	done
	write_instance_config "$instance_dir" "$(find_available_port)" "$initdb_args"
	rmdir "$lock" 2> /dev/null || true
}

# Ends the command if the PostgreSQL of an instance is not built, or does not
# run: after an upgrade of the system, a library it was built with may be gone.
check_postgres_works() {
	local bin="$INSTANCES_DIR/$1/install/bin" output
	if [ ! -x "$bin/postgres" ]; then
		die "PostgreSQL is not built in '$1'. Run 'pgdev setup $1' first."
	fi
	if ! output=$("$bin/postgres" --version 2>&1); then
		die "The PostgreSQL of '$1' does not run. 'pgdev build $1 --clean' builds it again and keeps the data. $output"
	fi
}

# Succeeds if the server of the instance runs.
is_running() {
	local instance_dir="$INSTANCES_DIR/$1"
	[ -x "$instance_dir/install/bin/pg_ctl" ] &&
		"$instance_dir/install/bin/pg_ctl" -D "$instance_dir/data" status &> /dev/null
}

# The settings of a server that pgdev or the user gives it are in server.conf in
# the instance directory, which postgresql.conf includes at its end. They stay
# when the cluster is made again, and postgresql.conf stays as initdb wrote it.
# Usage: set_server_setting <instance_name> <name> <value>
set_server_setting() {
	local instance_dir="$INSTANCES_DIR/$1" name=$2 value=$3
	local file="$instance_dir/server.conf" quote="'"
	{
		grep -v "^$name = " "$file" 2> /dev/null || true
		echo "$name = '${value//$quote/$quote$quote}'"
	} > "$file.new"
	mv "$file.new" "$file"
}

include_server_conf() {
	local postgresql_conf="$INSTANCES_DIR/$1/data/postgresql.conf"
	if ! grep -q "^include_if_exists = '../server.conf'" "$postgresql_conf"; then
		printf '\n%s\n%s\n' "# The settings of 'pgdev conf', which go before those above" \
			"include_if_exists = '../server.conf'" >> "$postgresql_conf"
	fi
}

# Creates the cluster of an instance that has its port: initdb, then the
# settings pgdev is responsible for.
# Usage: create_cluster <instance_name> [initdb args]
create_cluster() {
	local instance_name=$1 port
	local instance_dir="$INSTANCES_DIR/$1"
	port=$(get_instance_config "$1" port)
	shift

	msg_info "Initializing database cluster..."
	mkdir -p "$instance_dir/logs"
	if ! "$instance_dir/install/bin/initdb" -D "$instance_dir/data" --no-locale -E UTF8 "$@" > "$instance_dir/logs/initdb.log" 2>&1; then
		tail -n 15 "$instance_dir/logs/initdb.log" >&2
		die "initdb failed. Log: $instance_dir/logs/initdb.log"
	fi
	set_server_setting "$instance_name" port "$port"

	# The libraries that components need preloaded, each once
	local preload_libs
	preload_libs=$(sed -n 's/^requires_preload=//p' "$instance_dir/pgdev.manifest" 2> /dev/null | awk '!seen[$0]++' | paste -sd, - || true)
	if [ -n "$preload_libs" ] && ! grep -q '^shared_preload_libraries = ' "$instance_dir/server.conf"; then
		msg_info "Configuring shared_preload_libraries: $preload_libs"
		set_server_setting "$instance_name" shared_preload_libraries "$preload_libs"
	fi
	include_server_conf "$instance_name"
}

# Quotes initdb arguments for pgdev.conf, so that 'eval' gives them back.
quote_args() {
	[ $# -eq 0 ] || printf '%q ' "$@"
}

# Lists the git checkouts in an instance's src directory.
list_checkouts() {
	local dir
	for dir in "$1"/src/*/; do
		if [ -e "${dir}.git" ]; then echo "${dir%/}"; fi
	done
}

# Prints what a checkout holds that exists nowhere else: changed or new files,
# and commits that no other branch, tag or remote has.
unsaved_work() {
	local dir=$1 files commits branch
	files=$(git -C "$dir" status --porcelain 2> /dev/null | wc -l | tr -d ' ')
	if [ "$files" -gt 0 ]; then
		printf '\n  %s: %s changed or new files' "$dir" "$files"
	fi
	branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD 2> /dev/null || true)
	if [ -d "$dir/.git" ]; then
		# A clone takes all its branches with it
		commits=$(git -C "$dir" rev-list --count HEAD --branches --not --remotes --tags 2> /dev/null || echo 0)
	else
		commits=$(git -C "$dir" rev-list --count HEAD --not ${branch:+--exclude="$branch"} --branches --remotes --tags 2> /dev/null || echo 0)
	fi
	if [ "$commits" -gt 0 ]; then
		printf '\n  %s: %s commits that are on no other branch' "$dir" "$commits"
	fi
}

# Removes a git worktree from its repository, with the pgdev/* branch made for it.
remove_worktree() {
	local dir=$1 main_repo branch
	main_repo=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2> /dev/null) || return 0
	branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD || true)
	msg_info "Removing git worktree $dir..."
	git --git-dir="$main_repo" worktree remove --force "$dir" || return 0
	if [[ "$branch" == pgdev/* ]]; then
		git --git-dir="$main_repo" branch -q -D "$branch" || true
	fi
}

# --- Build settings: pgdev.env ---
# Each line has the form NAME="${NAME:-value}": the environment goes first, and
# what it gives is saved, so that the next command uses it too.

# Lists the variables a blueprint script takes from the environment: those it
# reads as ${NAME:-default}, except those of compilers and of libpq.
blueprint_variables() {
	cat "$@" 2> /dev/null | grep -oE '\$\{[A-Z][A-Z0-9_]*:?-' | tr -d '${:-' | sort -u |
		grep -vxE 'PGDEV_.*|PG(DATA|PORT|HOST|USER|DATABASE|OPTIONS)|(C|CPP|CXX|LD)FLAGS|PKG_CONFIG_PATH|PATH|HOME|USER|CC|CXX|TMPDIR|MAKEFLAGS|CCACHE_.*' || true
}

# Lists the settings that the scripts of an instance take.
instance_settings() {
	local file
	instance_scripts "$1" | while IFS= read -r file; do
		blueprint_variables "$file"
	done | sort -u
}

# Lists the variables that pgdev.env sets.
env_file_variables() {
	sed -nE 's/^([A-Za-z_][A-Za-z0-9_]*)=.*/\1/p' "$1" 2> /dev/null || true
}

# Prints what pgdev.env gives, without the environment of the caller, as
# NAME=value lines.
env_file_values() {
	[ -f "$1" ] || return 0
	# shellcheck disable=SC2016,SC2046
	env -i HOME="$HOME" PATH="$PATH" bash -c \
		'set -a; . "$1"; shift; for v; do printf "%s=%s\n" "$v" "${!v-}"; done' _ "$1" $(env_file_variables "$1")
}

# Prints the name in the list that is most like the given one, if any is close:
# the fewest letters to add, remove or change.
# Usage: similar_name <name> <list of names, one on each line>
similar_name() {
	awk -v a="$1" '
		function min(x, y) {return x < y ? x : y}
		{
			n = length(a); m = length($0)
			for (j = 0; j <= m; j++) d[0, j] = j
			for (i = 1; i <= n; i++) {
				d[i, 0] = i
				for (j = 1; j <= m; j++)
					d[i, j] = min(min(d[i-1, j], d[i, j-1]) + 1, d[i-1, j-1] + (substr(a, i, 1) != substr($0, j, 1)))
			}
			if (best == "" || d[n, m] < distance) {best = $0; distance = d[n, m]}
		}
		END {if (best != "" && distance <= 4) print best}' <<< "$2"
}

# Warns about what looks like a setting, in the environment or in pgdev.env, but
# is none or does nothing in this instance.
# Usage: warn_unused_settings <instance_name> <names in the environment>
WARNED=no
warn_unused_settings() {
	[ "$WARNED" = no ] || return 0
	WARNED=yes
	local env_file="$INSTANCES_DIR/$1/pgdev.env" used all prefixes name file similar
	used=$(instance_settings "$1")
	# shellcheck disable=SC2046
	all=$({ echo "$used"; blueprint_variables "$CORE_DIR"/blueprints/*.sh "$PGDEV_ROOT"/blueprints/*.sh; } | sed '/^$/d' | sort -u)
	# Those of a component start with the same word: PG_, POSTGIS_, ...
	prefixes=$(sed -n 's/_.*/_/p' <<< "$all" | sort -u | paste -sd '|' -)
	[ -n "$prefixes" ] || return 0
	for name in $({ echo "$2"; env_file_variables "$env_file"; } | grep -E "^($prefixes)" | sort -u); do
		if grep -qxF -e "$name" <<< "$used"; then continue; fi
		# Variables of PostgreSQL and of the tests of MobilityDB
		case "$name" in PG_CONFIG|PG_COLOR*|PG_TEST_*|PG_REGRESS*|MOBILITYDB_TESTS|MOBILITYDB_SOURCE_DIR) continue ;; esac
		# A script can also read a variable that has no default
		file=$(instance_scripts "$1" | while IFS= read -r file; do grep -lw -e "$name" "$file" || true; done)
		[ -z "$file" ] || continue
		if grep -qxF -e "$name" <<< "$all"; then
			msg_warning "$name does nothing here: no component of '$1' uses it."
		else
			similar=$(similar_name "$name" "$all")
			msg_warning "$name is not a setting.${similar:+ Is it $similar?} See 'pgdev settings $1'."
		fi
	done
}

# Prints a line for pgdev.env. The value is quoted, whatever is in it.
env_file_line() {
	local value=$2 c
	for c in '\' '"' '$' '`' '}'; do
		value=${value//"$c"/"\\$c"}
	done
	# A lone ' ends in a syntax error there, unless it has quotes of its own
	case "$value" in *"'"*) value="\"$value\"" ;; esac
	printf '%s="${%s:-%s}"\n' "$1" "$1" "$value"
}

# Loads pgdev.env and saves what the environment changes or adds in it. The
# names of the variables that changed are left in CHANGED_VARIABLES. With "keep"
# as the second argument, nothing is saved.
CHANGED_VARIABLES=""
load_build_settings() {
	local instance_dir=$1 save=${2:-save}
	local env_file="$instance_dir/pgdev.env" line name defaults known given
	local new_file="$env_file.$$"
	[ -f "$env_file" ] || touch "$env_file"
	defaults=$(env_file_values "$env_file")
	given=$(compgen -e)
	set -a
	# shellcheck disable=SC1090
	. "$env_file"
	set +a

	CHANGED_VARIABLES=""
	[ "$save" = save ] || return 0
	warn_unused_settings "$(basename "$instance_dir")" "$given"
	known=" $(env_file_variables "$env_file" | tr '\n' ' ')"
	while IFS= read -r line || [ -n "$line" ]; do
		name=${line%%=*}
		if [[ "$known" == *" $name "* ]] && ! grep -qxF -e "$name=${!name-}" <<< "$defaults"; then
			env_file_line "$name" "${!name-}"
			CHANGED_VARIABLES="$CHANGED_VARIABLES $name"
		else
			printf '%s\n' "$line"
		fi
	done < "$env_file" > "$new_file"
	for name in $(instance_settings "$(basename "$instance_dir")"); do
		if [[ "$known" != *" $name "* ]] && [ -n "${!name+set}" ]; then
			env_file_line "$name" "${!name}" >> "$new_file"
			export "${name?}"
			CHANGED_VARIABLES="$CHANGED_VARIABLES $name"
		fi
	done
	if [ -n "$CHANGED_VARIABLES" ]; then
		mv "$new_file" "$env_file"
		for name in $CHANGED_VARIABLES; do
			msg_info "Saved in pgdev.env: $name=${!name-}"
		done
	else
		rm "$new_file"
	fi
}

# --- Components ---
# pgdev.components in an instance lists its components, in the order in which
# they are built. The scripts of a component, <name>.configure.sh, <name>.build.sh,
# <name>.test.sh and <name>.clean.sh, are shared by all instances. A file with that name in the
# instance goes before the shared one. There it can have a number in front, as
# 03_mobilitydb.build.sh: without a list, that gives the components and the order.
STEPS="configure build test clean"

# Prints the script of a component that is in the instance itself, if any.
# Usage: own_script <instance> <component> <step>
own_script() {
	local file
	for file in "$INSTANCES_DIR/$1"/*"$2.$3.sh"; do
		if [ -f "$file" ] && [[ "${file##*/}" =~ ^([0-9]+[a-z]?_)?"$2"\."$3"\.sh$ ]]; then
			echo "$file"
			return 0
		fi
	done
}

# Prints the script that the instances share, if any. Those of the user go
# before those of the tool. Usage: shared_script <component> <step>
shared_script() {
	local dir
	for dir in "$PGDEV_ROOT/blueprints" "$CORE_DIR/blueprints"; do
		if [ -f "$dir/$1.$2.sh" ]; then
			echo "$dir/$1.$2.sh"
			return 0
		fi
	done
}

# Prints the script that a step of a component runs, or nothing if it has none.
component_script() {
	local file
	file=$(own_script "$1" "$2" "$3")
	echo "${file:-$(shared_script "$2" "$3")}"
}

# Lists the components of an instance in their order: those of pgdev.components,
# then those that only have scripts in the instance. If the instance has numbered
# scripts for all that is listed, as when those of an older instance are copied
# to a new one, the numbers give the order.
list_components() {
	local dir="$INSTANCES_DIR/$1" file listed own numbered
	listed=$(sed -E 's/#.*//; s/[[:space:]]//g; /^$/d' "$dir/pgdev.components" 2> /dev/null || true)
	own=$(for file in "$dir"/*.configure.sh "$dir"/*.build.sh; do
		if [ -f "$file" ]; then echo "${file##*/}"; fi
	done | LC_ALL=C sort | sed -E 's/\.(configure|build)\.sh$//')
	numbered=$(sed -nE 's/^[0-9]+[a-z]?_//p' <<< "$own")
	if [ -n "$numbered" ] && [ -z "$(grep -vxF -e "$numbered" <<< "$listed" || true)" ]; then
		listed=""
	fi
	printf '%s\n%s\n' "$listed" "$(sed -E 's/^[0-9]+[a-z]?_//' <<< "$own")" | awk 'NF && !seen[$0]++'
}

# Finds a component by its name, or by the name of a script of it.
find_component() {
	local wanted
	wanted=$(printf '%s\n' "$2" | sed -E 's/\.(configure|build|test|clean)\.sh$//; s/^[0-9]+[a-z]?_//')
	if [ -n "$wanted" ] && grep -qxF -e "$wanted" <<< "$(list_components "$1")"; then
		echo "$wanted"
		return 0
	fi
	msg_error "Instance '$1' has no component '$2'. It has: $(list_components "$1" | paste -sd ' ' -)"
	return 1
}

# Ends the command if a component is in the list but has no scripts.
check_components() {
	local name
	for name in $(list_components "$1"); do
		if [ -z "$(component_script "$1" "$name" configure)$(component_script "$1" "$name" build)" ]; then
			die "There are no scripts for '$name', which $INSTANCES_DIR/$1/pgdev.components lists."
		fi
	done
}

# Lists the configure and build scripts that an instance uses.
instance_scripts() {
	local name step
	for name in $(list_components "$1"); do
		for step in configure build; do
			component_script "$1" "$name" "$step"
		done
	done | sed '/^$/d'
}

# What pgdev knows of a component is in state/<component>, as key=value lines:
# its source, the settings it was configured with, and what was built and when.
get_state() {
	sed -n "s/^$3=//p" "$INSTANCES_DIR/$1/state/$2" 2> /dev/null | head -n 1 || true
}

# Usage: set_state <instance> <component> <key> <value>
set_state() {
	local file="$INSTANCES_DIR/$1/state/$2"
	mkdir -p "${file%/*}"
	{
		grep -v "^$3=" "$file" 2> /dev/null || true
		echo "$3=$4"
	} > "$file.new"
	mv "$file.new" "$file"
}

# Prints the source directory of a component: what its scripts reported, or else
# what a CMake build or the src directory shows, for scripts that report nothing.
component_source() {
	local instance_dir="$INSTANCES_DIR/$1" name=$2 dir base
	dir=$(get_state "$1" "$name" source)
	if [ -z "$dir" ]; then
		dir=$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$instance_dir/build-$name/CMakeCache.txt" 2> /dev/null || true)
	fi
	if [ -z "$dir" ]; then
		for dir in "$instance_dir"/src/*/ ""; do
			base=$(basename "$dir" | tr '[:upper:]' '[:lower:]' | tr -d '_-')
			case "$base" in
				"$name"|"$name"[0-9]*|"$name"ql*) break ;;
			esac
		done
	fi
	echo "${dir%/}"
}

# Prints the commit of a source directory, if it is a git checkout itself.
source_commit() {
	if [ -e "$1/.git" ]; then git -C "$1" rev-parse HEAD 2> /dev/null || true; fi
}

# Prints a checksum of the uncommitted changes of a source directory, if any.
source_changes() {
	if [ -e "$1/.git" ] && ! git -C "$1" diff --quiet HEAD 2> /dev/null; then
		git -C "$1" diff HEAD | git hash-object --stdin
	fi
}

# Prints the settings that the configure script of a component uses.
component_settings() {
	local script name
	script=$(component_script "$1" "$2" configure)
	for name in $(blueprint_variables "$script") $(env_file_variables "$INSTANCES_DIR/$1/pgdev.env"); do
		if grep -qw -- "$name" "$script" 2> /dev/null; then
			echo "setting.$name=${!name-}"
		fi
	done | sort -u
}

# Says why a component must be configured before it is built, or prints nothing.
why_configure() {
	local instance_name=$1 name=$2 variable script checksum
	script=$(component_script "$1" "$2" configure)
	[ -n "$script" ] || return 0
	case "$(get_state "$1" "$name" configure)" in
		needed) echo "not configured in this instance yet" && return 0 ;;
		cleaned) echo "cleaned" && return 0 ;;
	esac
	if [ -n "$(get_state "$1" "$name" configured_at)" ]; then
		checksum=$(get_state "$1" "$name" script)
		if [ "$(grep '^setting\.' "$INSTANCES_DIR/$1/state/$name" || true)" != "$(component_settings "$1" "$name")" ]; then
			echo "settings changed since it was configured"
		elif [ -n "$checksum" ] && [ "$checksum" != "$(cksum < "$script")" ]; then
			echo "its script changed since it was configured"
		fi
	elif [ -f "$INSTANCES_DIR/$1/pgdev.components" ]; then
		echo "not configured yet"
	else
		# Configured before pgdev kept a state: only what changes now is known
		for variable in $CHANGED_VARIABLES; do
			if grep -qw -- "$variable" "$script"; then
				echo "$variable changed"
				return 0
			fi
		done
	fi
}

# Takes the instance for this process, as two builds at once would mix.
lock_instance() {
	local lock="$INSTANCES_DIR/$1/.lock" pid
	if ! (set -C; echo $$ > "$lock") 2> /dev/null; then
		pid=$(cat "$lock" 2> /dev/null || true)
		if [ -n "$pid" ] && kill -0 "$pid" 2> /dev/null; then
			die "Another pgdev command (process $pid) works on '$1'. Try again when it is done."
		fi
		echo $$ > "$lock"
	fi
	# shellcheck disable=SC2064
	trap "rm -f '$lock'" EXIT
}

# Sets the environment of the blueprint scripts.
# Usage: prepare_build <instance_name> [keep], see load_build_settings
VERBOSE=auto
JOBS=""
CPUS=""
prepare_build() {
	local instance_dir="$INSTANCES_DIR/$1" dir
	export PGDEV_INSTANCE=$1
	export PGDEV_INSTANCE_DIR="$instance_dir"
	export PGDEV_INSTALL_DIR="$instance_dir/install"
	export PGDEV_SRC_DIR="$instance_dir/src"
	export PGDEV_LIB="$CORE_DIR/lib/blueprint.sh"
	check_components "$1"
	mkdir -p "$PGDEV_SRC_DIR" "$instance_dir/logs"
	load_build_settings "$instance_dir" "${2-}"

	# Nothing of the instance that the shell has active may get into a build
	unset PGDATA PGPORT PGHOST PGHOSTADDR PGDATABASE PGSERVICE PG_CONFIG
	export PATH="$PGDEV_INSTALL_DIR/bin:$PATH"

	# The compilers of ccache, which makes the same build in another instance
	# quick. PGDEV_CCACHE=no turns it off.
	if [ "${PGDEV_CCACHE:-yes}" != no ] && command -v ccache > /dev/null; then
		for dir in /usr/lib64/ccache /usr/lib/ccache /opt/homebrew/opt/ccache/libexec /usr/local/opt/ccache/libexec; do
			if [ -d "$dir" ]; then
				export PATH="$dir:$PATH" CCACHE_BASEDIR="${CCACHE_BASEDIR:-$INSTANCES_DIR}"
				break
			fi
		done
	fi

	if [ -n "$CPUS" ] && ! command -v taskset > /dev/null; then
		die "--cpus needs taskset, which this system does not have. Use -j."
	fi
	if [ -z "$JOBS" ]; then
		JOBS=${PGDEV_JOBS:-$(${CPUS:+taskset -c "$CPUS"} nproc 2> /dev/null || sysctl -n hw.ncpu 2> /dev/null || echo 4)}
	fi
	export PGDEV_JOBS=$JOBS
}

# Runs a script with its output in a log. In a terminal the output is shown too;
# otherwise only the result, and the errors if it fails.
# Usage: run_logged <what> <log file> <script> [args]
run_logged() {
	local what=$1 log=$2 script=$3 status=0 start=$SECONDS
	shift 3
	local -a command=(bash "$script")
	[ -z "$CPUS" ] || command=(taskset -c "$CPUS" "${command[@]}")
	msg_info "$what..."
	if [ "$VERBOSE" = yes ] || { [ "$VERBOSE" = auto ] && [ -t 1 ]; }; then
		"${command[@]}" "$@" 2>&1 | tee "$log" || status=$?
	else
		"${command[@]}" "$@" > "$log" 2>&1 < /dev/null || status=$?
		if [ "$status" -ne 0 ]; then show_errors "$log" >&2; fi
	fi
	if [ "$status" -ne 0 ]; then
		msg_error "$what failed after $((SECONDS - start)) s. Log: $log"
		return 1
	fi
	local warnings
	warnings=$(grep -c 'warning:' "$log" || true)
	[ "$warnings" -eq 0 ] && warnings="" || warnings=", $warnings warnings"
	msg_info "$what: done in $((SECONDS - start)) s$warnings. Log: $log"
}

# Shows the lines of a log that say what went wrong, or else its end.
show_errors() {
	local errors
	errors=$(grep -nE '^not ok|error:|Error [0-9]+|ERROR|\*\*\* |undefined reference|FAILED|[Ff]atal|CMake Error|not found' "$1" | head -n 20 || true)
	if [ -n "$errors" ]; then
		echo "$errors" | cut -c1-300
		echo "..."
		tail -n 5 "$1" | cut -c1-300
	else
		tail -n 20 "$1" | cut -c1-300
	fi
}

# Configures a component, and keeps the settings and the source it used.
configure_component() {
	local instance_name=$1 name=$2 script before after
	local instance_dir="$INSTANCES_DIR/$1"
	script=$(component_script "$1" "$2" configure)
	[ -n "$script" ] || return 0
	before=$(component_source "$instance_name" "$name")

	export PGDEV_REPORT="$instance_dir/logs/$name.report"
	: > "$PGDEV_REPORT"
	run_logged "Configuring $name" "$instance_dir/logs/$name.configure.log" "$script" || return 1

	local built
	built=$(grep '^built_' "$instance_dir/state/$name" 2> /dev/null || true)
	mkdir -p "$instance_dir/state"
	{
		grep '^source=' "$PGDEV_REPORT" | tail -n 1 || true
		component_settings "$instance_name" "$name"
		echo "script=$(cksum < "$script")"
		echo "configured_at=$(date '+%Y-%m-%d %H:%M:%S')"
		[ -z "$built" ] || echo "$built"
	} > "$instance_dir/state/$name"
	rm "$PGDEV_REPORT"
	after=$(component_source "$instance_name" "$name")
	if [ -n "$before" ] && [ "$before" != "$after" ]; then
		msg_info "The source of $name is now $after. It was $before."
	fi
}

# Removes what a component compiled, so that all of it is compiled again.
clean_component() {
	local instance_name=$1 name=$2 script
	# In a clone there is nothing yet
	[ "$(get_state "$1" "$2" configure)" != needed ] || return 0
	script=$(component_script "$1" "$2" clean)
	# The shared script cleans where the shared build script builds
	export PGDEV_OWN_BUILD=no
	if [ -n "$(own_script "$1" "$2" build)" ]; then PGDEV_OWN_BUILD=yes; fi
	run_logged "Cleaning $name" "$INSTANCES_DIR/$1/logs/$name.clean.log" "$script" || return 1
	if [ -n "$(component_script "$1" "$2" configure)" ]; then
		set_state "$1" "$2" configure cleaned
	fi
}

# state/files/<component> lists the files of install/ that the builds of a
# component wrote. Its own time is that of the last build, so a file of the list
# that changed later was installed by something else, such as 'make install' by
# hand, and pgdev does not know which code it is.

# Adds the files that a build wrote since it started to the list.
# Usage: record_installed <instance> <component> <file made at the start> <log>
record_installed() {
	local install="$INSTANCES_DIR/$1/install" list="$INSTANCES_DIR/$1/state/files/$2" written other
	[ -d "$install" ] || return 0
	mkdir -p "${list%/*}"
	# cmake leaves a file alone that is the same already, and says so
	written=$({
		(cd "$install" && find . -type f -cnewer "$3" | sed 's#^\./##')
		awk -v start="-- Up-to-date: $install/" 'index($0, start) == 1 {print substr($0, length(start) + 1)}' "$4"
	} | sort -u)
	{
		cat "$list" 2> /dev/null || true
		echo "$written"
	} | sed '/^$/d' | sort -u > "$list.new"
	mv "$list.new" "$list"
	[ -n "$written" ] || return 0
	# A file is of the component that wrote it last
	for other in "$INSTANCES_DIR/$1"/state/files/*; do
		if [ "$other" != "$list" ] && grep -qxF -e "$written" "$other"; then
			grep -vxF -e "$written" "$other" > "$other.new" || true
			touch -r "$other" "$other.new"
			mv "$other.new" "$other"
		fi
	done
}

# Lists the files of a component that were installed after its last build.
installed_by_hand() {
	local instance_dir="$INSTANCES_DIR/$1" list="$INSTANCES_DIR/$1/state/files/$2"
	if [ -s "$list" ] && [ -d "$instance_dir/install" ]; then
		# The time of change, as an installed file can have an old time of its own
		(cd "$instance_dir/install" && find . -type f -cnewer "$list") | sed 's#^\./##' | grep -xF -f "$list" || true
	fi
}

# Builds and installs a component, and keeps which code it was.
build_component() {
	local instance_name=$1 name=$2 why script dir commit changes
	local instance_dir="$INSTANCES_DIR/$1"
	why=$(why_configure "$instance_name" "$name")
	if [ -n "$why" ]; then
		msg_info "$name: $why, so it is configured first."
		configure_component "$instance_name" "$name" || return 1
	fi
	script=$(component_script "$instance_name" "$name" build)
	[ -n "$script" ] || return 0

	# The code as it is now, since it may change while it is compiled
	dir=$(component_source "$instance_name" "$name")
	commit=$(source_commit "$dir")
	changes=$(source_changes "$dir")
	local start="$instance_dir/state/build-start" log="$instance_dir/logs/$name.build.log"
	mkdir -p "$instance_dir/state"
	: > "$start"
	if ! run_logged "Building $name" "$log" "$script"; then
		# It may have installed a part, which is then of no commit
		if [ -d "$instance_dir/install" ] && [ -n "$(find "$instance_dir/install" -type f -cnewer "$start" | head -n 1)" ]; then
			for commit in built_at built_commit built_changes; do
				set_state "$instance_name" "$name" "$commit" ""
			done
			record_installed "$instance_name" "$name" "$start" "$log"
		fi
		rm -f "$start"
		return 1
	fi
	record_installed "$instance_name" "$name" "$start" "$log"
	rm -f "$start"
	set_state "$instance_name" "$name" built_at "$(date '+%Y-%m-%d %H:%M:%S')"
	set_state "$instance_name" "$name" built_commit "$commit"
	set_state "$instance_name" "$name" built_changes "$changes"
}

# --- Command Functions ---
# Each subcommand has its own dedicated function.

list_templates() {
	ls "$PGDEV_ROOT/templates" "$CORE_DIR/templates" 2> /dev/null | grep -v ':$' | sort -u | paste -sd ' ' -
}

cmd_new() {
	# --- Argument Parsing ---
	if [ $# -ne 2 ]; then
		die "$(command_usage new)"
	fi
	local instance_name=$1
	local template_name=$2
	shift 2

	# --- Validation ---
	check_instance_name "$instance_name"
	local instance_dir="$INSTANCES_DIR/$instance_name"
	# The user's own templates go before those of the tool
	local template_dir="$PGDEV_ROOT/templates/$template_name"
	[ -d "$template_dir" ] || template_dir="$CORE_DIR/templates/$template_name"

	if [ -d "$instance_dir" ]; then
		msg_error "Instance '$instance_name' already exists."
		return 1
	fi
	if [ -z "$template_name" ] || [ ! -d "$template_dir" ]; then
		die "Template '$template_name' not found. There are: $(list_templates)"
	fi

	# --- Scaffolding ---
	msg_info "Scaffolding new instance '$instance_name' from template '$template_name'..."
	mkdir -p "$instance_dir"
	# Copy the contents of the template directory into the new instance directory.
	cp -Lr "$template_dir/." "$instance_dir/"
	# Create the empty manifest file for the build process.
	touch "$instance_dir/pgdev.manifest"
	load_build_settings "$instance_dir"
	msg_info "Instance scaffolding complete at: $instance_dir"
}

cmd_setup() {
	[ $# -ge 1 ] || die "$(command_usage setup)"
	local instance_name="" component components
	while [ $# -gt 0 ]; do
		parse_build_option "$@" || die "$(command_usage setup)"
		if [ "$SHIFT" -eq 0 ]; then
			[ -z "$instance_name" ] || die "$(command_usage setup)"
			instance_name=$1
			SHIFT=1
		fi
		shift "$SHIFT"
	done
	check_instance_exists "$instance_name"
	components=$(list_components "$instance_name")
	[ -n "$components" ] || die "Instance '$instance_name' has no component. List them in $INSTANCES_DIR/$instance_name/pgdev.components."

	lock_instance "$instance_name"
	prepare_build "$instance_name"
	for component in $components; do
		configure_component "$instance_name" "$component"
		build_component "$instance_name" "$component"
	done
	msg_info "Setup for instance '$instance_name' is complete."
}

# Takes an option of the build commands from the arguments. SHIFT gets the number
# of arguments it used, 0 if the first is not an option.
SHIFT=0
parse_build_option() {
	SHIFT=1
	case "$1" in
		-v|--verbose) VERBOSE=yes ;;
		-q|--quiet) VERBOSE=no ;;
		-j|--cpus)
			[ -n "${2-}" ] || return 1
			if [ "$1" = -j ]; then JOBS=$2; else CPUS=$2; fi
			SHIFT=2
			;;
		-j[0-9]*) JOBS=${1#-j} ;;
		-*) return 1 ;;
		*) SHIFT=0 ;;
	esac
}

cmd_init() {
	if [ $# -lt 1 ]; then
		die "$(command_usage init)"
	fi
	local instance_name=$1
	shift
	# Anything left over (after an optional literal '--') is passed straight
	# through to initdb. Useful for flags this tool doesn't model directly,
	# e.g. authenticated TDE: pgdev init myinst -- --data-encryption=256
	# --data-encryption-method=gcm-siv --no-key-wrap
	if [ "${1-}" = "--" ]; then
		shift
	fi
	check_instance_exists "$instance_name"
	local instance_dir="$INSTANCES_DIR/$instance_name"
	check_postgres_works "$instance_name"
	if [ -e "$instance_dir/data" ]; then
		die "Instance '$instance_name' has a cluster already. 'pgdev reinit $instance_name' replaces it."
	fi

	# One is left if an earlier initdb failed
	rm -f "$instance_dir/pgdev.conf"
	reserve_port "$instance_dir" "$(quote_args "$@")"
	create_cluster "$instance_name" "$@"
}

cmd_reinit() {
	# Instance name is optional (falls back to the active instance, like
	# start/stop/restart/status). Anything after a literal '--' is passed to
	# initdb instead of the arguments the cluster was created with, which are
	# used again otherwise: an encrypted instance stays encrypted.
	local instance_name_arg=""
	if [ $# -gt 0 ] && [ "$1" != "--" ]; then
		instance_name_arg=$1
		shift
	fi
	# A new shell activates the default instance, so a program that leaves the
	# name out would wipe that one without knowing.
	if [ -z "$instance_name_arg" ] && [ ! -t 0 ]; then
		die "'pgdev reinit' wipes a cluster: outside of a terminal, name the instance."
	fi
	local instance_name
	instance_name=$(get_instance_name "$instance_name_arg")
	local instance_dir="$INSTANCES_DIR/$instance_name"

	# Read the existing configuration before destroying anything.
	check_postgres_works "$instance_name"
	local port initdb_args
	port=$(get_instance_config "$instance_name" port)
	initdb_args=$(get_instance_config "$instance_name" initdb_args)
	if [ "${1-}" = "--" ]; then
		shift
		initdb_args=$(quote_args "$@")
	elif [ $# -gt 0 ]; then
		die "$(command_usage reinit)"
	fi

	stop_instance "$instance_name"
	msg_info "Removing data directory..."
	rm -rf "$instance_dir/data"

	# The port stays the same, the version may have changed.
	write_instance_config "$instance_dir" "$port" "$initdb_args"
	eval "create_cluster \"\$instance_name\" $initdb_args"
	start_instance "$instance_name"
}

cmd_create() {
	# --- Argument Parsing ---
	if [ $# -lt 2 ]; then
		die "$(command_usage create)"
	fi
	local instance_name=$1
	local template_name=$2
	shift 2
	# Anything left over (after an optional literal '--') is forwarded to
	# cmd_init, which passes it straight through to initdb.
	if [ "${1-}" = "--" ]; then
		shift
	fi
	local -a extra_initdb_args=("$@")

	# --- 1. Scaffold the Instance ---
	cmd_new "$instance_name" "$template_name"

	# --- 2. Build the Instance ---
	cmd_setup "$instance_name"

	# --- 2. Initialize the Cluster ---
	cmd_init "$instance_name" -- "${extra_initdb_args[@]}"

	# --- 3. Start the Server ---
	start_instance "$instance_name"
}

# Stops the server of an instance if it runs.
stop_instance() {
	if is_running "$1"; then
		msg_info "Stopping instance '$1'..."
		"$INSTANCES_DIR/$1/install/bin/pg_ctl" -s -m fast -D "$INSTANCES_DIR/$1/data" stop
	fi
}

cmd_delete() {
	local usage force=no name
	usage=$(command_usage delete)
	local -a names=()
	for name in "$@"; do
		case "$name" in
			-f|--force) force=yes ;;
			-*) die "$usage" ;;
			*)
				check_instance_exists "$name"
				names+=("$name")
				;;
		esac
	done
	[ ${#names[@]} -gt 0 ] || die "$usage"

	# --- 1. Refuse to lose work, before any instance is touched ---
	local dir unsaved=""
	if [ "$force" = no ]; then
		for name in "${names[@]}"; do
			while IFS= read -r dir; do
				[ -z "$dir" ] || unsaved+=$(unsaved_work "$dir")
			done <<< "$(list_checkouts "$INSTANCES_DIR/$name")"
		done
		if [ -n "$unsaved" ]; then
			msg_error "Nothing deleted, because this work exists only here:$unsaved"
			die "Save it on another branch or remote, or use 'pgdev delete --force'."
		fi
	fi

	for name in "${names[@]}"; do
		delete_instance "$name"
	done
}

delete_instance() {
	local instance_name=$1
	local instance_dir="$INSTANCES_DIR/$instance_name"

	stop_instance "$instance_name"

	# --- 2. Clean up git worktrees and pgdev branches ---
	# In a worktree .git is a file, pointing to the main repository
	local dir
	while IFS= read -r dir; do
		if [ -n "$dir" ] && [ -f "$dir/.git" ]; then
			remove_worktree "$dir"
		fi
	done <<< "$(list_checkouts "$instance_dir")"

	# --- 3. Warn if this is the default instance ---
	local pgsql_symlink="$PGDEV_ROOT/pgsql"
	if [ -L "$pgsql_symlink" ]; then
		local default_name
		default_name=$(basename "$(readlink "$pgsql_symlink")")
		if [ "$default_name" = "$instance_name" ]; then
			msg_info "Removing default instance symlink (was pointing to '$instance_name')."
			rm "$pgsql_symlink"
		fi
	fi

	# --- 4. Remove the instance directory ---
	msg_info "Removing instance directory: $instance_dir"
	rm -rf "$instance_dir"
	msg_info "Instance '$instance_name' deleted."
}

cmd_ctl() {
	local action=$1
	shift
	local instance_name port
	instance_name=$(get_instance_name "${1-}")
	port=$(get_instance_config "$instance_name" port)

	case "$action" in
		status)
			if is_running "$instance_name"; then
				local pid
				pid=$(head -n 1 "$INSTANCES_DIR/$instance_name/data/postmaster.pid")
				msg_info "Instance '$instance_name' is RUNNING on port $port (PID: $pid)."
			else
				msg_info "Instance '$instance_name' is STOPPED."
			fi
			;;
		start)
			if is_running "$instance_name"; then
				msg_info "Instance '$instance_name' is already running on port $port."
			else
				start_instance "$instance_name"
			fi
			;;
		stop)
			if is_running "$instance_name"; then
				stop_instance "$instance_name"
			else
				msg_info "Instance '$instance_name' is not running."
			fi
			;;
		restart)
			stop_instance "$instance_name"
			start_instance "$instance_name"
			;;
	esac
}

# Starts the server of an instance. If it fails, shows what it wrote to its log.
start_instance() {
	local instance_dir="$INSTANCES_DIR/$1" port log_size
	check_postgres_works "$1"
	port=$(get_instance_config "$1" port)
	if port_is_busy "$port"; then
		die "Port $port of '$1' is used by another server. Stop that one, or run 'pgdev conf $1 port=<port>'."
	fi
	touch "$instance_dir/postgresql.log"
	log_size=$(wc -c < "$instance_dir/postgresql.log")
	if ! "$instance_dir/install/bin/pg_ctl" -s -w -D "$instance_dir/data" -l "$instance_dir/postgresql.log" start; then
		tail -c +$((log_size + 1)) "$instance_dir/postgresql.log" | tail -n 15 >&2
		die "Instance '$1' did not start. Its log: $instance_dir/postgresql.log"
	fi
	msg_info "Instance '$1' runs on port $port."
}

# Prints the variables that make programs use an instance, as NAME=value lines.
# PGHOST is there because a libpq of the system looks for its socket elsewhere.
instance_variables() {
	local instance_dir="$INSTANCES_DIR/$1" port
	port=$(get_instance_config "$1" port)
	printf '%s\n' "PGDEV_INSTANCE=$1" "PGDATA=$instance_dir/data" "PGPORT=$port" \
		"PGHOST=localhost" "PG_CONFIG=$instance_dir/install/bin/pg_config"
}

# Makes this process use an instance.
use_instance() {
	local variables line
	variables=$(instance_variables "$1")
	unset PGHOSTADDR PGSERVICE
	while IFS= read -r line; do
		export "${line?}"
	done <<< "$variables"
	export PGDATABASE="${PGDATABASE:-postgres}"
	export PATH="$INSTANCES_DIR/$1/install/bin:$PATH"
}

cmd_env() {
	local shell=sh instance_name variables line
	if [ "${1-}" = "--fish" ]; then
		shell=fish
		shift
	fi
	instance_name=$(get_instance_name "${1-}")
	variables=$(instance_variables "$instance_name")
	while IFS= read -r line; do
		if [ "$shell" = fish ]; then
			printf "set -gx %s '%s'\n" "${line%%=*}" "${line#*=}"
		else
			printf "export %s=%q\n" "${line%%=*}" "${line#*=}"
		fi
	done <<< "$variables"
	if [ "$shell" = fish ]; then
		printf "fish_add_path -gP '%s'\n" "$INSTANCES_DIR/$instance_name/install/bin"
	else
		printf 'export PATH=%q:"$PATH"\n' "$INSTANCES_DIR/$instance_name/install/bin"
	fi
}

cmd_exec() {
	[ $# -ge 2 ] || die "$(command_usage exec)"
	local instance_name=$1
	shift
	[ "$1" != "--" ] || shift
	check_instance_exists "$instance_name"
	use_instance "$instance_name"
	exec "$@"
}

cmd_psql() {
	local instance_name=""
	case "${1-}" in
		""|-*) ;;
		*)
			instance_name=$1
			shift
			;;
	esac
	instance_name=$(get_instance_name "$instance_name")
	check_postgres_works "$instance_name"
	if ! is_running "$instance_name"; then
		die "Instance '$instance_name' is not running. Start it with 'pgdev start $instance_name'."
	fi
	[ "${1-}" != "--" ] || shift
	use_instance "$instance_name"
	exec "$INSTANCES_DIR/$instance_name/install/bin/psql" "$@"
}

cmd_logs() {
	local instance_name="" lines=50 follow=no
	while [ $# -gt 0 ]; do
		case "$1" in
			-f|--follow) follow=yes ;;
			-n)
				[[ "${2-}" =~ ^[0-9]+$ ]] || die "$(command_usage logs)"
				lines=$2
				shift
				;;
			-*) die "$(command_usage logs)" ;;
			*) instance_name=$1 ;;
		esac
		shift
	done
	instance_name=$(get_instance_name "$instance_name")
	local log_file="$INSTANCES_DIR/$instance_name/postgresql.log"
	[ -f "$log_file" ] || die "Instance '$instance_name' has no log yet: it was never started."
	if [ "$follow" = yes ]; then
		exec tail -n "$lines" -f "$log_file"
	fi
	tail -n "$lines" "$log_file"
}

cmd_conf() {
	local instance_name="" setting name
	case "${1-}" in
		""|*=*) ;;
		*)
			instance_name=$1
			shift
			;;
	esac
	instance_name=$(get_instance_name "$instance_name")
	local instance_dir="$INSTANCES_DIR/$instance_name"
	if [ ! -f "$instance_dir/data/postgresql.conf" ]; then
		die "Instance '$instance_name' has no cluster yet. Create it with 'pgdev init $instance_name'."
	fi

	if [ $# -eq 0 ]; then
		if [ -t 1 ]; then
			exec ${EDITOR:-vi} "$instance_dir/data/postgresql.conf"
		fi
		# Without a terminal an editor is of no use
		msg_info "Settings in $instance_dir/server.conf, over those of data/postgresql.conf:"
		cat "$instance_dir/server.conf" 2> /dev/null || true
		return 0
	fi

	for setting in "$@"; do
		name=${setting%%=*}
		if [ "$name" = "$setting" ]; then
			# What a running server uses, or else what it would start with
			if is_running "$instance_name"; then
				(cmd_exec "$instance_name" psql -XAtq -v ON_ERROR_STOP=1 -c "SHOW $name")
			else
				"$instance_dir/install/bin/postgres" -C "$name" -D "$instance_dir/data"
			fi
			continue
		fi
		[[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_.]*$ ]] || die "'$name' is not the name of a setting."
		set_server_setting "$instance_name" "$name" "${setting#*=}"
		if [ "$name" = port ]; then
			sed "s/^port=.*/port=${setting#*=}/" "$instance_dir/pgdev.conf" > "$instance_dir/pgdev.conf.new"
			mv "$instance_dir/pgdev.conf.new" "$instance_dir/pgdev.conf"
		fi
	done
	case "$*" in
		*=*) ;;
		*) return 0 ;;
	esac
	include_server_conf "$instance_name"

	# The server reads its files with -C as it does at start: a mistake shows now
	if ! "$instance_dir/install/bin/postgres" -C port -D "$instance_dir/data" > /dev/null; then
		die "The server will not start with this. Correct $instance_dir/server.conf."
	fi
	if is_running "$instance_name"; then
		"$instance_dir/install/bin/pg_ctl" -s -D "$instance_dir/data" reload
		msg_info "Saved and reloaded. Some settings, such as shared_buffers, need 'pgdev restart $instance_name'."
	else
		msg_info "Saved in $instance_dir/server.conf."
	fi
}

# Prints the state of an instance: running, stopped, no-cluster, not-built, or
# broken if its PostgreSQL does not start, as when a system library is gone.
instance_status() {
	local instance_dir="$INSTANCES_DIR/$1"
	if [ ! -x "$instance_dir/install/bin/postgres" ]; then
		echo not-built
	elif ! "$instance_dir/install/bin/postgres" --version > /dev/null 2>&1; then
		echo broken
	elif [ ! -f "$instance_dir/data/PG_VERSION" ]; then
		echo no-cluster
	elif is_running "$1"; then
		echo running
	else
		echo stopped
	fi
}

# Prints the version of the PostgreSQL that is installed in an instance.
instance_version() {
	"$INSTANCES_DIR/$1/install/bin/pg_config" --version 2> /dev/null ||
		sed -n 's/^version=//p' "$INSTANCES_DIR/$1/pgdev.conf" 2> /dev/null || true
}

default_instance() {
	if [ -L "$PGDEV_ROOT/pgsql" ]; then basename "$(readlink "$PGDEV_ROOT/pgsql")"; fi
}

# Prints a string for JSON, or null if it is empty.
json_string() {
	local value=$1
	if [ -z "$value" ]; then
		printf null
		return 0
	fi
	value=${value//\\/\\\\}
	value=${value//\"/\\\"}
	value=${value//$'\t'/\\t}
	value=${value//$'\n'/\\n}
	printf '"%s"' "$value"
}

cmd_list() {
	local json=no name status port pid version default separator="" broken=no
	case "${1-}" in
		"") ;;
		--json) json=yes ;;
		*) die "$(command_usage list)" ;;
	esac
	default=$(default_instance)
	if [ "$json" = yes ]; then
		printf '['
	else
		printf '%-26s %-11s %-6s %-8s %s\n' INSTANCE STATUS PORT PID VERSION
	fi
	local instance_dir
	for instance_dir in "$INSTANCES_DIR"/*/; do
		[ -d "$instance_dir" ] || continue
		name=$(basename "$instance_dir")
		status=$(instance_status "$name")
		port=$(sed -n 's/^port=//p' "$instance_dir/pgdev.conf" 2> /dev/null || true)
		pid=""
		[ "$status" != running ] || pid=$(head -n 1 "$instance_dir/data/postmaster.pid")
		version=$(instance_version "$name")
		if [ "$json" = yes ]; then
			printf '%s\n  {"name": %s, "status": "%s", "port": %s, "pid": %s, "version": %s, "default": %s}' \
				"$separator" "$(json_string "$name")" "$status" "${port:-null}" "${pid:-null}" "$(json_string "$version")" \
				"$([ "$name" = "$default" ] && echo true || echo false)"
			separator=,
		else
			[ "$status" != broken ] || broken=yes
			[ "$name" != "$default" ] || name="$name *"
			printf '%-26s %-11s %-6s %-8s %s\n' "$name" "$status" "${port:--}" "${pid:--}" "${version#PostgreSQL }"
		fi
	done
	if [ "$json" = yes ]; then
		printf '\n]\n'
		return 0
	fi
	if [ -n "$default" ]; then
		printf '\n* the default instance, which new shells activate\n'
	fi
	if [ "$broken" = yes ]; then
		printf "\nbroken: PostgreSQL misses a library, as after an upgrade of the system. 'pgdev build <name> --clean'\nbuilds it again and keeps the data.\n"
	fi
}

# Compares what was built with the source as it is now: yes, no, or nothing if
# that is not known.
is_up_to_date() {
	local dir=$3
	if [ -z "$(get_state "$1" "$2" built_at)" ] || [ ! -e "$dir/.git" ] || [ -n "$(installed_by_hand "$1" "$2")" ]; then
		return 0
	fi
	if [ "$(get_state "$1" "$2" built_commit)" = "$(source_commit "$dir")" ] &&
		[ "$(get_state "$1" "$2" built_changes)" = "$(source_changes "$dir")" ]; then
		echo yes
	else
		echo no
	fi
}

cmd_info() {
	local json=no instance_name="" arg
	for arg in "$@"; do
		case "$arg" in
			--json) json=yes ;;
			-*) die "$(command_usage info)" ;;
			*) instance_name=$arg ;;
		esac
	done
	instance_name=$(get_instance_name "$instance_name")
	local instance_dir="$INSTANCES_DIR/$instance_name"
	local status port pid="" version size config assertions=no llvm=no openssl=no
	status=$(instance_status "$instance_name")
	port=$(sed -n 's/^port=//p' "$instance_dir/pgdev.conf" 2> /dev/null || true)
	[ "$status" != running ] || pid=$(head -n 1 "$instance_dir/data/postmaster.pid")
	version=$(instance_version "$instance_name")
	size=$(du -sm "$instance_dir" 2> /dev/null | cut -f1)
	for config in "$instance_dir"/install/include/postgresql/server/pg_config.h "$instance_dir"/install/include/server/pg_config.h; do
		if [ -f "$config" ]; then
			if grep -q '^#define USE_ASSERT_CHECKING 1' "$config"; then assertions=yes; fi
			if grep -q '^#define USE_LLVM 1' "$config"; then llvm=yes; fi
			if grep -q '^#define USE_OPENSSL 1' "$config"; then openssl=yes; fi
		fi
	done

	if [ "$json" = yes ]; then
		local true_yes='s/^yes$/true/; s/^no$/false/; s/^$/null/'
		printf '{\n  "name": %s, "status": "%s", "port": %s, "pid": %s, "version": %s,\n' \
			"$(json_string "$instance_name")" "$status" "${port:-null}" "${pid:-null}" "$(json_string "$version")"
		printf '  "assertions": %s, "llvm": %s, "openssl": %s, "size_mb": %s,\n' \
			"$(sed "$true_yes" <<< "$assertions")" "$(sed "$true_yes" <<< "$llvm")" "$(sed "$true_yes" <<< "$openssl")" "${size:-null}"
		printf '  "directory": %s,\n  "bin": %s,\n  "data": %s,\n  "log": %s,\n  "settings": {' \
			"$(json_string "$instance_dir")" "$(json_string "$instance_dir/install/bin")" \
			"$(json_string "$instance_dir/data")" "$(json_string "$instance_dir/postgresql.log")"
	else
		echo "Instance     $instance_name$([ "$instance_name" != "$(default_instance)" ] || echo ' (the default)')"
		echo "Status       $status${pid:+ (PID $pid)}${port:+, port $port}"
		if [ "$status" = broken ]; then
			echo "             $("$instance_dir/install/bin/postgres" --version 2>&1 | head -n 1 || true)"
			echo "             'pgdev build $instance_name --clean' builds it again and keeps the data"
		fi
		echo "Version      ${version:-none} (assertions: $assertions, LLVM: $llvm, OpenSSL: $openssl)"
		echo "Directory    $instance_dir ($size MB)"
		echo "             with: $(cd "$instance_dir" && ls -d install/bin data server.conf postgresql.log pgdev.env pgdev.components logs test-runs 2> /dev/null | tr '\n' ' ')"
		echo "Settings     (pgdev.env)"
	fi

	# The settings, with their values as a build would see them now
	local name separator="" values
	values=$(env_file_values "$instance_dir/pgdev.env")
	while IFS= read -r arg; do
		[ -n "$arg" ] || continue
		if [ "$json" = yes ]; then
			printf '%s\n    "%s": %s' "$separator" "${arg%%=*}" "$(json_string "${arg#*=}")"
			separator=,
		else
			echo "  $arg"
		fi
	done <<< "$values"

	# The components: which code is installed, and is it that of the source now
	local dir branch commit built_at built_commit built_changes up_to_date step own by_hand
	[ "$json" = yes ] && printf '\n  },\n  "components": [' || echo "Components"
	separator=""
	for name in $(list_components "$instance_name"); do
		own=""
		for step in $STEPS; do
			[ -z "$(own_script "$instance_name" "$name" "$step")" ] || own="$own $step"
		done
		dir=$(component_source "$instance_name" "$name")
		commit=$(source_commit "$dir")
		branch=""
		[ -z "$commit" ] || branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD || true)
		built_at=$(get_state "$instance_name" "$name" built_at)
		built_commit=$(get_state "$instance_name" "$name" built_commit)
		built_changes=$(get_state "$instance_name" "$name" built_changes)
		by_hand=$(installed_by_hand "$instance_name" "$name")
		up_to_date=$(is_up_to_date "$instance_name" "$name" "$dir")
		if [ "$json" = yes ]; then
			printf '%s\n    {"name": "%s", "source": %s, "branch": %s, "commit": %s,\n' \
				"$separator" "$name" "$(json_string "$dir")" "$(json_string "$branch")" "$(json_string "$commit")"
			printf '     "own_scripts": [%s],\n' "$(sed 's/^ //; s/ /", "/g; s/..*/"&"/' <<< "$own")"
			printf '     "built_at": %s, "built_commit": %s, "built_with_changes": %s, "up_to_date": %s, "installed_by_hand": %s}' \
				"$(json_string "$built_at")" "$(json_string "$built_commit")" \
				"$([ -n "$built_changes" ] && echo true || echo false)" "$(sed "$true_yes" <<< "$up_to_date")" \
				"$([ ! -s "$instance_dir/state/files/$name" ] && echo null || { [ -n "$by_hand" ] && echo true || echo false; })"
			separator=,
			continue
		fi
		printf '  %-12s %s\n' "$name" "${dir:-(source not known)}${branch:+ [$branch]}${commit:+ ${commit:0:10}}"
		[ -z "$own" ] || printf '  %-12s own scripts:%s\n' "" "$own"
		if [ -n "$built_at" ]; then
			printf '  %-12s built %s%s%s\n' "" "$built_at" "${built_commit:+ from ${built_commit:0:10}}" "${built_changes:+ with uncommitted changes}"
			[ "$up_to_date" != no ] || printf '  %-12s NOT UP TO DATE: the source has changed since then\n' ""
			if [ -n "$by_hand" ]; then
				printf '  %-12s INSTALLED BY HAND since then: %s, not known from which code\n' "" \
					"$(wc -l <<< "$by_hand" | tr -d ' ') files, such as $({ grep -E '\.(so|dylib)$' <<< "$by_hand" || echo "$by_hand"; } | head -n 1)"
			fi
		elif [ -n "$(get_state "$instance_name" "$name" configured_at)" ]; then
			printf '  %-12s no build that finished since it was configured\n' ""
		else
			printf '  %-12s not built, or before pgdev kept the commit\n' ""
		fi
	done
	[ "$json" = no ] || printf '\n  ]\n}\n'
}

# Copies a file or directory, sharing the blocks where the file system can.
copy_tree() {
	cp -a --reflink=auto "$1" "$2"
}

cmd_clone() {
	local with_data=no arg
	local -a names=()
	for arg in "$@"; do
		case "$arg" in
			--with-data) with_data=yes ;;
			-*) die "$(command_usage clone)" ;;
			*) names+=("$arg") ;;
		esac
	done
	[ ${#names[@]} -eq 2 ] || die "$(command_usage clone)"
	local source=${names[0]} new=${names[1]}
	check_instance_exists "$source"
	check_instance_name "$new"
	local source_dir="$INSTANCES_DIR/$source" new_dir="$INSTANCES_DIR/$new"
	[ ! -e "$new_dir" ] || die "Instance '$new' already exists."
	check_postgres_works "$source"
	if [ "$(uname)" != Linux ] || ! command -v python3 > /dev/null; then
		die "clone needs Linux and python3: it changes the library paths in the binaries. Create a new instance instead."
	fi
	if [ "$with_data" = yes ] && [ ! -f "$source_dir/data/PG_VERSION" ]; then
		die "Instance '$source' has no cluster to copy. Leave out --with-data."
	fi

	# --- 1. Scripts, settings and what is installed ---
	msg_info "Copying '$source' to '$new'..."
	mkdir "$new_dir"
	# An unfinished copy is of no use
	# shellcheck disable=SC2064
	trap "rm -rf '$new_dir'" EXIT
	local file dir name line
	for file in "$source_dir"/*.sh "$source_dir"/pgdev.components "$source_dir"/pgdev.env "$source_dir"/pgdev.manifest "$source_dir"/server.conf; do
		[ ! -f "$file" ] || copy_tree "$file" "$new_dir/"
	done
	# install, and any other prefix that a component installed something in
	local -a copied=()
	for dir in "$source_dir"/*/; do
		name=$(basename "$dir")
		case "$name" in
			src|data|logs|state|test-runs|build*) continue ;;
		esac
		if [ "$name" = install ] || [ -d "$dir/lib" ] || [ -d "$dir/lib64" ]; then
			copy_tree "$source_dir/$name" "$new_dir/$name"
			copied+=("$new_dir/$name")
		fi
	done
	python3 -I "$CORE_DIR/lib/relocate.py" "$source_dir" "$new_dir" "${copied[@]}" ||
		die "Could not make the copy independent of '$source'."

	# --- 2. What was built, for 'pgdev info'. The build trees are not copied, so
	# a component is configured when it is built the next time. ---
	for name in $(list_components "$source"); do
		set_state "$new" "$name" configure needed
		set_state "$new" "$name" source "$(component_source "$source" "$name")"
		# What was installed by hand is as unknown in the copy
		[ -z "$(installed_by_hand "$source" "$name")" ] || continue
		for line in built_at built_commit built_changes; do
			set_state "$new" "$name" "$line" "$(get_state "$source" "$name" "$line")"
		done
		if [ -f "$source_dir/state/files/$name" ]; then
			mkdir -p "$new_dir/state/files"
			cp "$source_dir/state/files/$name" "$new_dir/state/files/$name"
		fi
	done

	# --- 3. The cluster ---
	local initdb_args=""
	[ ! -f "$source_dir/pgdev.conf" ] || initdb_args=$(get_instance_config "$source" initdb_args)
	reserve_port "$new_dir" "$initdb_args"
	if [ "$with_data" = yes ]; then
		msg_info "Copying the data of '$source'..."
		if is_running "$source"; then
			(use_instance "$source" && pg_basebackup -D "$new_dir/data" -c fast -X stream)
		else
			copy_tree "$source_dir/data" "$new_dir/data"
			rm -f "$new_dir/data/postmaster.pid" "$new_dir/data/postmaster.opts"
		fi
		set_server_setting "$new" port "$(get_instance_config "$new" port)"
		include_server_conf "$new"
	else
		eval "create_cluster \"\$new\" $initdb_args"
	fi
	trap - EXIT
	start_instance "$new"
	msg_info "'$new' is independent of '$source'. 'pgdev build $new <component>' configures and builds in it."
}

cmd_switch() {
	# Should never get here
	msg_error "This command should be implemented by the shell wrapper as it needs to modify environment variables"
}

cmd_default() {
	if [ $# -ne 1 ]; then
		die "$(command_usage default)"
	fi
	local instance_name=$1
	check_instance_exists "$instance_name"

	local pgsql_symlink="$PGDEV_ROOT/pgsql"

	# Remove existing symlink if present.
	if [ -L "$pgsql_symlink" ]; then
		local old_default
		old_default=$(basename "$(readlink "$pgsql_symlink")")
		if [ "$old_default" = "$instance_name" ]; then
			msg_info "Instance '$instance_name' is already the default."
			return 0
		fi
		rm "$pgsql_symlink"
	fi

	ln -s "instances/$instance_name" "$pgsql_symlink"
	msg_info "Default instance set to '$instance_name'."
}

# Usage: cmd_components <configure|build> <instance_name> [component...]
cmd_components() {
	local action=$1 instance_name="" component clean=no
	local -a wanted=()
	shift
	while [ $# -gt 0 ]; do
		if [ "$action $1" = "build --clean" ]; then
			clean=yes
			shift
			continue
		fi
		parse_build_option "$@" || die "$(command_usage "$action")"
		if [ "$SHIFT" -eq 0 ]; then
			if [ -z "$instance_name" ]; then
				instance_name=$1
				check_instance_exists "$instance_name"
			else
				component=$(find_component "$instance_name" "$1")
				wanted+=("$component")
			fi
			SHIFT=1
		fi
		shift "$SHIFT"
	done
	[ -n "$instance_name" ] || die "$(command_usage "$action")"
	if [ ${#wanted[@]} -eq 0 ]; then
		while IFS= read -r component; do
			[ -z "$component" ] || wanted+=("$component")
		done <<< "$(list_components "$instance_name")"
	fi

	if [ "$clean" = yes ]; then
		for component in ${wanted[@]+"${wanted[@]}"}; do
			[ -n "$(component_script "$instance_name" "$component" clean)" ] ||
				die "There is no clean script for '$component'. Give the instance a $component.clean.sh, or clean its source by hand."
		done
	fi

	lock_instance "$instance_name"
	prepare_build "$instance_name"
	for component in ${wanted[@]+"${wanted[@]}"}; do
		[ "$clean" = no ] || clean_component "$instance_name" "$component"
		"${action}_component" "$instance_name" "$component"
	done
	if [ "$action" = build ] && is_running "$instance_name"; then
		msg_info "The server still has the old code: 'pgdev restart $instance_name'."
	fi
}

# Lists the settings of an instance or a template: the value, or in parentheses
# the default of the script, and what the comment of the script says of it.
cmd_settings() {
	local name="" component="" template=no arg
	for arg in "$@"; do
		case "$arg" in
			--template) template=yes ;;
			-*) die "$(command_usage settings)" ;;
			*)
				if [ -z "$name" ]; then
					name=$arg
				elif [ -z "$component" ]; then
					component=$arg
				else
					die "$(command_usage settings)"
				fi
				;;
		esac
	done
	[ -n "$name" ] || die "$(command_usage settings)"
	if [ "$template" = yes ]; then
		# A template has the same files as an instance
		if [ -d "$PGDEV_ROOT/templates/$name" ]; then
			INSTANCES_DIR="$PGDEV_ROOT/templates"
		elif [ -d "$CORE_DIR/templates/$name" ]; then
			INSTANCES_DIR="$CORE_DIR/templates"
		else
			die "Template '$name' not found. There are: $(list_templates)"
		fi
	else
		check_instance_exists "$name"
	fi
	local components values script step setting value default about listed
	components=$(list_components "$name")
	[ -z "$component" ] || components=$(find_component "$name" "$component")
	values=$(env_file_values "$INSTANCES_DIR/$name/pgdev.env")

	for component in $components; do
		echo "$component"
		listed=" "
		for step in configure build; do
			script=$(component_script "$name" "$component" "$step")
			[ -n "$script" ] || continue
			# In the order of the comment, which often explains one after the other
			for setting in $(awk '/^[^#]/ {exit} $2 ~ /^[A-Z][A-Z0-9]*_[A-Z0-9_]+$/ {print $2}' "$script") $(blueprint_variables "$script"); do
				[[ "$listed" != *" $setting "* ]] || continue
				listed="$listed$setting "
				value=$(sed -n "s/^$setting=//p" <<< "$values" | head -n 1)
				if [ -z "$value" ]; then
					default=$(grep -oE "\\\$\\{$setting:?-[^}]*" "$script" | head -n 1 | sed -E 's/^[^-]*-//')
					# One that the script works out has a $ in it
					case "$default" in
						"\$HOME"*) value="(~${default#\$HOME})" ;;
						""|*\$*) value=- ;;
						*) value="($default)" ;;
					esac
				fi
				about=$(awk -v s="$setting" '
					/^[^#]/ {exit}
					$1 == "#" && $2 == s {on = 1; $1 = $2 = ""; text = $0; next}
					on && /^#      / {$1 = ""; text = text $0; next}
					on {exit}
					END {sub(/^ +/, "", text); gsub(/  +/, " ", text); print text}' "$script")
				if [ ${#value} -gt 26 ]; then
					printf '  %-24s %s\n%s' "$setting" "$value" "${about:+$(printf '  %-24s %-26s %s' "" "" "$about")
}"
				else
					printf '  %-24s %-26s %s\n' "$setting" "$value" "$about"
				fi
			done
		done
	done | sed 's/ *$//'
}

# Shows which scripts an instance uses, or changes whether it has its own.
cmd_scripts() {
	local instance_name="" name="" step="" change="" arg
	for arg in "$@"; do
		case "$arg" in
			--own|--shared) change=${arg#--} ;;
			-*) die "$(command_usage scripts)" ;;
			*)
				if [ -z "$instance_name" ]; then
					instance_name=$arg
				elif [ -z "$name" ]; then
					check_instance_exists "$instance_name"
					name=$(find_component "$instance_name" "$arg")
				elif [ -z "$step" ] && [[ " $STEPS " == *" $arg "* ]]; then
					step=$arg
				else
					die "$(command_usage scripts)"
				fi
				;;
		esac
	done
	[ -n "$instance_name" ] || die "$(command_usage scripts)"
	check_instance_exists "$instance_name"

	local names=${name:-$(list_components "$instance_name")} steps=${step:-$STEPS} own shared kind
	if [ "$change" = own ]; then
		# Only what is changed should be a copy, as it does not get updates
		[ -n "$step" ] || die "Say which script the instance gets a copy of: pgdev scripts $instance_name <component> <$(tr ' ' '|' <<< "$STEPS")> --own"
		own=$(own_script "$instance_name" "$name" "$step")
		shared=$(shared_script "$name" "$step")
		[ -z "$own" ] || die "'$instance_name' has its own already: $own"
		[ -n "$shared" ] || die "There is no shared $step script for '$name'."
		cp "$shared" "$INSTANCES_DIR/$instance_name/$name.$step.sh"
		msg_info "Only '$instance_name' uses this one, change it as you like: $INSTANCES_DIR/$instance_name/$name.$step.sh"
		return 0
	fi
	if [ "$change" = shared ] && [ ! -f "$INSTANCES_DIR/$instance_name/pgdev.components" ]; then
		# The numbers in the names of the scripts gave the order until now
		list_components "$instance_name" > "$INSTANCES_DIR/$instance_name/pgdev.components"
	fi

	for name in $names; do
		for step in $steps; do
			own=$(own_script "$instance_name" "$name" "$step")
			shared=$(shared_script "$name" "$step")
			if [ "$change" = shared ] && [ -n "$own" ]; then
				if [ -z "$shared" ]; then
					msg_info "Kept, as there is no shared one: $own"
				elif cmp -s "$own" "$shared"; then
					rm "$own"
					msg_info "$name $step: shared now. The own script was the same."
				else
					local old="$own.old" number=1
					while [ -e "$old" ]; do
						number=$((number + 1))
						old="$own.old$number"
					done
					mv "$own" "$old"
					msg_info "$name $step: shared now. The own script is kept as $old."
				fi
			elif [ -z "$change" ] && [ -n "$own$shared" ]; then
				kind=shared
				if [ -n "$own" ]; then
					kind=own
					if [ -n "$shared" ] && cmp -s "$own" "$shared"; then kind="own (the same as the shared one)"; fi
				fi
				printf '%-12s %-10s %s  %s\n' "$name" "$step" "${own:-$shared}" "$kind"
			fi
		done
	done
}

# Runs the tests of a component. Everything they write goes in a directory of
# its own, test-runs/<run>.
cmd_test() {
	local instance_name="" component="" run="" script
	while [ $# -gt 0 ]; do
		case "$1" in
			--)
				shift
				break
				;;
			--name)
				run=${2-}
				check_instance_name "$run"
				shift 2
				continue
				;;
		esac
		parse_build_option "$@" || die "$(command_usage test)"
		if [ "$SHIFT" -eq 0 ]; then
			if [ -z "$instance_name" ]; then
				instance_name=$1
				check_instance_exists "$instance_name"
			elif [ -z "$component" ]; then
				component=$(find_component "$instance_name" "$1")
			else
				die "$(command_usage test)"
			fi
			SHIFT=1
		fi
		shift "$SHIFT"
	done
	[ -n "$component" ] || die "$(command_usage test)"

	local instance_dir="$INSTANCES_DIR/$instance_name" name=$component
	script=$(component_script "$instance_name" "$name" test)
	[ -n "$script" ] || die "There are no tests for '$name': no script $name.test.sh."
	mkdir -p "$instance_dir/test-runs"
	if [ -n "$run" ]; then
		mkdir "$instance_dir/test-runs/$run" 2> /dev/null || die "There is a test run '$run' already: $instance_dir/test-runs/$run"
	else
		local number=1
		until mkdir "$instance_dir/test-runs/$name-$number" 2> /dev/null; do number=$((number + 1)); done
		run="$name-$number"
	fi
	export PGDEV_TEST_DIR="$instance_dir/test-runs/$run"

	# Several tests can run at once, and only a build changes the settings
	prepare_build "$instance_name" keep
	if [ -n "$(installed_by_hand "$instance_name" "$name")" ]; then
		msg_info "NOTE: $name was installed by hand after its last build. The tests use that, not what 'pgdev build' made."
	elif [ "$(is_up_to_date "$instance_name" "$name" "$(component_source "$instance_name" "$name")")" = no ]; then
		msg_info "NOTE: the source of $name changed since it was built. The tests use what is installed: 'pgdev build $instance_name $name'."
	fi
	if [ -f "$instance_dir/pgdev.conf" ]; then use_instance "$instance_name"; fi

	local status=0 log="$PGDEV_TEST_DIR/output.log" results
	cd "$PGDEV_TEST_DIR"
	run_logged "Testing $name" "$log" "$script" "$@" || status=1
	if grep -qE '^(ok|not ok) ' "$log"; then
		results="$(grep -cE '^ok ' "$log" || true) ok, $(grep -cE '^not ok ' "$log" || true) not ok"
		msg_info "$results"
	fi
	return "$status"
}

# The commands, as "group|command and arguments|description". Both 'pgdev help'
# and 'pgdev <command> --help' come from here.
command_table() {
	cat <<-'EOF'
	Create|create <name> <template> [-- initdb args]|Everything at once: new, setup, init and start.
	Create|new <name> <template>|Makes the directory of an instance from a template.
	Create|setup <name> [options]|Configures and builds all components.
	Create|init <name> [-- initdb args]|Creates the cluster and chooses a port.
	Create|reinit [name] [-- initdb args]|Wipes the cluster and creates it again: same port, settings and initdb args.
	Create|clone <name> <new> [--with-data]|Copies an instance, in seconds. It gets its own port, and an empty cluster unless --with-data.
	Create|delete [--force] <name>...|Stops and removes instances. Refuses if a source tree has unsaved work.
	Use|list [--json]|Lists the instances with their status, port and version.
	Use|info [name] [--json]|Shows paths, build settings, and which code each component was built from.
	Use|start [name]|Starts the server.
	Use|stop [name]|Stops the server.
	Use|restart [name]|Restarts the server.
	Use|status [name]|Says if the server runs.
	Use|psql [name] [psql args]|Runs the psql of the instance, on the database postgres unless one is given.
	Use|exec <name> <command> [args]|Runs a command with the PATH, PGPORT and so on of an instance.
	Use|logs [name] [-n lines] [-f]|Shows the end of the server log. -f follows it.
	Use|conf [name] [setting[=value]...]|Shows or changes server settings. Without any, opens postgresql.conf in $EDITOR.
	Shell|switch <name/default/off>|Activates an instance in the current shell (fish plugin).
	Shell|env [--fish] [name]|Prints what activates an instance: eval "$(pgdev env <name>)"
	Shell|default <name>|Makes an instance the one that new shells activate.
	Build|configure <name> [component...] [options]|Gets the source of components and configures them. All without a component.
	Build|build <name> [component...] [--clean] [options]|Compiles and installs components, configured again if needed. --clean compiles all of it.
	Build|settings <name> [component]|Lists the build settings with their values. --template <template> for those of a template.
	Build|scripts <name> [component [step]] [--own/--shared]|Shows which scripts are used. --own copies one to the instance, to change it there.
	Build|test <name> <component> [--name run] [options] [-- args]|Runs the tests of a component. The results go in test-runs/<run>.
	EOF
}

command_usage() {
	command_table | awk -F'|' -v c="$1" '{split($2, w, " ")} w[1] == c {print "Usage: pgdev " $2 "\n" $3}'
}

cmd_help() {
	echo "pgdev - PostgreSQL development environments, built from source"
	echo ""
	echo "Usage: pgdev <command> [arguments]"
	command_table | awk -F'|' '
		$1 != group {group = $1; print "\n" group ":"}
		length($2) > 44 {printf "  %s\n  %44s %s\n", $2, "", $3; next}
		{printf "  %-44s %s\n", $2, $3}'
	echo ""
	echo "Options of setup, configure, build and test:"
	echo "  -v, -q         Show all output, or only the result (as when not in a terminal). A log is always kept."
	echo "  -j N           Jobs at the same time. --cpus LIST runs on some processors only, as 0-3."
	echo ""
	echo "Build settings are variables, as PG_VERSION, PG_BUILD_TYPE or MOBILITYDB_SRC. They are in pgdev.env"
	echo "of the instance. One given to new, setup, configure or build is saved there:"
	echo "  PG_VERSION=17 pgdev create pg17 base"
	echo "'pgdev settings <name>' lists them."
	echo ""
	echo "Where [name] is left out, the active instance is meant${PGDEV_INSTANCE:+: $PGDEV_INSTANCE}."
	echo "Templates: $(list_templates)"
	echo "Instances are in $INSTANCES_DIR."
}

# --- Main Dispatcher ---
main() {
	# If no command is given, show usage and exit.
	if [[ $# -eq 0 ]]; then
		cmd_help
		exit 1
	fi

	# Get the command and shift the arguments.
	local command="$1" arg
	shift

	# 'pgdev <command> --help', unless it is an argument for another program
	for arg in "$@"; do
		case "$arg" in
			--) break ;;
			-h|--help)
				command_usage "$command"
				return 0
				;;
		esac
		case "$command" in
			exec|psql) break ;;
		esac
	done

	# This case statement is the core router.
	# It calls the appropriate function based on the command.
	case "$command" in
		# Instance Creation & Setup
		create|new|setup|init|reinit|delete)
			"cmd_$command" "$@"
			;;

		# Daily Management
		list|ls)
			cmd_list "$@"
			;;
		info|clone)
			"cmd_$command" "$@"
			;;
		start|stop|restart|status)
			cmd_ctl "$command" "$@"
			;;

		# Shell Environment
		switch|default)
			"cmd_$command" "$@"
			;;

		# Development & Interaction
		configure|build)
			cmd_components "$command" "$@"
			;;
		test|scripts|settings|psql|exec|env|logs|conf)
			"cmd_$command" "$@"
			;;

		# Help
		help|-h|--help)
			cmd_help
			;;
		*)
			die "Unknown command '$command'. See 'pgdev help'."
			;;
	esac
}

# --- Execute the script ---
# This passes all script arguments to your main function.
main "$@"
