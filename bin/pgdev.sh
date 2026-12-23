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
# Define the path to the tool's internal files.
CORE_DIR="$PGDEV_ROOT/.core"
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
	while echo "$used_ports" | grep -q -x "$port" || port_is_busy "$port"; do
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
		die "The PostgreSQL of '$1' does not run, build it again: $output"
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
	"$instance_dir/install/bin/initdb" -D "$instance_dir/data" --no-locale -E UTF8 "$@"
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

# Lists the variables that pgdev.env sets.
env_file_variables() {
	sed -nE 's/^([A-Za-z_][A-Za-z0-9_]*)=.*/\1/p' "$1" 2> /dev/null || true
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
# names of the variables that changed are left in CHANGED_VARIABLES.
CHANGED_VARIABLES=""
load_build_settings() {
	local instance_dir=$1
	local env_file="$instance_dir/pgdev.env" line name defaults known
	[ -f "$env_file" ] || touch "$env_file"
	# shellcheck disable=SC2016
	defaults=$(env -i HOME="$HOME" PATH="$PATH" bash -c \
		'set -a; . "$1"; shift; for v; do printf "%s=%s\n" "$v" "${!v-}"; done' _ "$env_file" $(env_file_variables "$env_file"))
	set -a
	# shellcheck disable=SC1090
	. "$env_file"
	set +a

	CHANGED_VARIABLES=""
	known=" $(env_file_variables "$env_file" | tr '\n' ' ')"
	while IFS= read -r line || [ -n "$line" ]; do
		name=${line%%=*}
		if [[ "$known" == *" $name "* ]] && ! grep -qxF -e "$name=${!name-}" <<< "$defaults"; then
			env_file_line "$name" "${!name-}"
			CHANGED_VARIABLES="$CHANGED_VARIABLES $name"
		else
			printf '%s\n' "$line"
		fi
	done < "$env_file" > "$env_file.new"
	for name in $(blueprint_variables "$instance_dir"/*.configure.sh "$instance_dir"/*.build.sh); do
		if [[ "$known" != *" $name "* ]] && [ -n "${!name+set}" ]; then
			env_file_line "$name" "${!name}" >> "$env_file.new"
			export "${name?}"
			CHANGED_VARIABLES="$CHANGED_VARIABLES $name"
		fi
	done
	if [ -n "$CHANGED_VARIABLES" ]; then
		mv "$env_file.new" "$env_file"
		for name in $CHANGED_VARIABLES; do
			msg_info "Saved in pgdev.env: $name=${!name-}"
		done
	else
		rm "$env_file.new"
	fi
}

# --- Components ---
# A component is a set of scripts, such as 03_mobilitydb.configure.sh and
# 03_mobilitydb.build.sh. Its name is 'mobilitydb'; the prefix gives the order.

# Lists the components of an instance in their order, with the prefix.
list_components() {
	local file
	for file in "$INSTANCES_DIR/$1"/*.configure.sh "$INSTANCES_DIR/$1"/*.build.sh; do
		if [ -f "$file" ]; then
			basename "$file" | sed -E 's/\.(configure|build)\.sh$//'
		fi
	done | LC_ALL=C sort -u
}

component_name() {
	printf '%s\n' "$1" | sed -E 's/^[0-9]+[a-z]?_//'
}

# Finds a component by its name, also with its prefix or as a file name.
find_component() {
	local wanted component
	wanted=$(printf '%s\n' "$2" | sed -E 's/\.(configure|build|test)\.sh$//')
	for component in $(list_components "$1"); do
		if [ "$component" = "$wanted" ] || [ "$(component_name "$component")" = "$wanted" ]; then
			echo "$component"
			return 0
		fi
	done
	msg_error "Instance '$1' has no component '$2'. It has: $(list_components "$1" | sed -E 's/^[0-9]+[a-z]?_//' | tr '\n' ' ')"
	return 1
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
	local script="$INSTANCES_DIR/$1/$2.configure.sh" name
	for name in $(blueprint_variables "$script") $(env_file_variables "$INSTANCES_DIR/$1/pgdev.env"); do
		if grep -qw -- "$name" "$script" 2> /dev/null; then
			echo "setting.$name=${!name-}"
		fi
	done | sort -u
}

# Says why a component must be configured before it is built, or prints nothing.
why_configure() {
	local instance_name=$1 component=$2 name variable
	local file="$INSTANCES_DIR/$1/state/$(component_name "$2")"
	[ -f "$INSTANCES_DIR/$1/$2.configure.sh" ] || return 0
	if [ -f "$file" ]; then
		if ! grep -q '^configured_at=' "$file"; then
			echo "not configured yet"
		elif [ "$(grep '^setting\.' "$file")" != "$(component_settings "$1" "$2")" ]; then
			echo "settings changed since it was configured"
		fi
	else
		# Configured before pgdev kept a state: only what changes now is known
		for variable in $CHANGED_VARIABLES; do
			if grep -qw -- "$variable" "$INSTANCES_DIR/$1/$2.configure.sh"; then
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
	mkdir -p "$PGDEV_SRC_DIR" "$instance_dir/logs"
	load_build_settings "$instance_dir"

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
	errors=$(grep -nE 'error:|Error [0-9]+|ERROR|\*\*\* |undefined reference|FAILED|[Ff]atal|CMake Error|not found' "$1" | head -n 20 || true)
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
	local instance_name=$1 component=$2 name before after line
	local instance_dir="$INSTANCES_DIR/$1"
	name=$(component_name "$component")
	[ -f "$instance_dir/$component.configure.sh" ] || return 0
	before=$(component_source "$instance_name" "$name")

	export PGDEV_REPORT="$instance_dir/logs/$name.report"
	: > "$PGDEV_REPORT"
	run_logged "Configuring $name" "$instance_dir/logs/$name.configure.log" "$instance_dir/$component.configure.sh" || return 1

	local built
	built=$(grep '^built_' "$instance_dir/state/$name" 2> /dev/null || true)
	mkdir -p "$instance_dir/state"
	{
		grep '^source=' "$PGDEV_REPORT" | tail -n 1 || true
		component_settings "$instance_name" "$component"
		echo "configured_at=$(date '+%Y-%m-%d %H:%M:%S')"
		[ -z "$built" ] || echo "$built"
	} > "$instance_dir/state/$name"
	rm "$PGDEV_REPORT"
	after=$(component_source "$instance_name" "$name")
	if [ -n "$before" ] && [ "$before" != "$after" ]; then
		msg_info "The source of $name is now $after. It was $before."
	fi
}

# Builds and installs a component, and keeps which code it was.
build_component() {
	local instance_name=$1 component=$2 name why dir commit changes
	local instance_dir="$INSTANCES_DIR/$1"
	name=$(component_name "$component")
	why=$(why_configure "$instance_name" "$component")
	if [ -n "$why" ]; then
		msg_info "$name: $why, so it is configured first."
		configure_component "$instance_name" "$component" || return 1
	fi
	[ -f "$instance_dir/$component.build.sh" ] || return 0

	# The code as it is now, since it may change while it is compiled
	dir=$(component_source "$instance_name" "$name")
	commit=$(source_commit "$dir")
	changes=$(source_changes "$dir")
	run_logged "Building $name" "$instance_dir/logs/$name.build.log" "$instance_dir/$component.build.sh" || return 1
	if [ -f "$instance_dir/state/$name" ]; then
		set_state "$instance_name" "$name" built_at "$(date '+%Y-%m-%d %H:%M:%S')"
		set_state "$instance_name" "$name" built_commit "$commit"
		set_state "$instance_name" "$name" built_changes "$changes"
	fi
}

# --- Command Functions ---
# Each subcommand has its own dedicated function.

cmd_new() {
	# --- Argument Parsing ---
	if [ $# -ne 2 ]; then
		msg_error "Usage: pgdev new <instance_name> <template_name>"
		return 1
	fi
	local instance_name=$1
	local template_name=$2
	shift 2

	# --- Validation ---
	check_instance_name "$instance_name"
	local instance_dir="$INSTANCES_DIR/$instance_name"
	local template_dir="$CORE_DIR/templates/$template_name"

	if [ -d "$instance_dir" ]; then
		msg_error "Instance '$instance_name' already exists."
		return 1
	fi
	if [ ! -d "$template_dir" ]; then
		msg_error "Template '$template_name' not found in '$CORE_DIR/templates'."
		return 1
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
	[ -n "$components" ] || die "Instance '$instance_name' has no component: no .configure.sh or .build.sh script."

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
		die "Usage: pgdev init <instance_name> [-- <extra initdb args>]"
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
		die "Usage: pgdev reinit [instance_name] [-- <extra initdb args>]"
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
		msg_error "Usage: pgdev create <instance_name> <template_name> [-- <extra initdb args>]"
		return 1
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
	local usage="Usage: pgdev delete [--force] <instance_name>..."
	local force=no name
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

cmd_list() {
	# Check if any instances exist to provide a friendlier message if not.
	if [ -z "$(ls -A "$INSTANCES_DIR")" ]; then
		msg_info "No pgdev instances found."
		return 0
	fi

	# Determine the default instance once before the loop.
	local default_instance_name=""
	local pgsql_symlink="$HOME/pgdev/pgsql"
	if [[ -L "$pgsql_symlink" ]]; then
		# Safely resolve the symlink and get the base directory name.
		default_instance_name=$(basename "$(readlink "$pgsql_symlink")")
	fi

	# Print a formatted header for the table.
	echo ""
	printf "%-25s %-10s %-8s %-8s %-s\n" "INSTANCE" "STATUS" "PORT" "PID" "VERSION"
	printf -- '-%.0s' {1..80} # Prints a horizontal line
	echo ""

	# Loop through each directory in the INSTANCES_DIR.
	for instance_dir in "$INSTANCES_DIR"/*; do
		# Skip if it's not a directory (e.g., a file was placed here).
		if [[ ! -d "$instance_dir" ]]; then
			continue
		fi

		local instance_name=$(basename "$instance_dir")
		local conf_file="$instance_dir/pgdev.conf"

		# Skip if the instance is not fully configured.
		if [[ ! -f "$conf_file" ]]; then
			continue
		fi

		# Read configuration details from the instance's pgdev.conf file.
		local port=$(grep '^port=' "$conf_file" | cut -d'=' -f2)
		local version=$(grep '^version=' "$conf_file" | cut -d'=' -f2)
		local data_dir="$instance_dir/data"
		local pg_ctl="$instance_dir/install/bin/pg_ctl"

		# Check the instance's status and get the PID if running.
		local status="STOPPED"
		local pid="-"
		if "$pg_ctl" -D "$data_dir" status &>/dev/null; then
			status="RUNNING"
			pid=$(head -n 1 "$data_dir/postmaster.pid")
		fi

		# Prepare the display name, adding a '*' if it's the default.
		local display_name="$instance_name"
		if [[ "$instance_name" == "$default_instance_name" ]]; then
			display_name="* $instance_name"
		fi

		# Print the formatted row with all the instance's details.
		printf "%-25s %-10s %-8s %-8s %-s\n" "$display_name" "$status" "$port" "$pid" "$version"
	done
	echo ""
}

cmd_switch() {
	# Should never get here
	msg_error "This command should be implemented by the shell wrapper as it needs to modify environment variables"
}

cmd_default() {
	if [ $# -ne 1 ]; then
		msg_error "Usage: pgdev default <instance_name>"
		return 1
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
	local action=$1 instance_name="" component
	local -a wanted=()
	shift
	while [ $# -gt 0 ]; do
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

	lock_instance "$instance_name"
	prepare_build "$instance_name"
	for component in ${wanted[@]+"${wanted[@]}"}; do
		"${action}_component" "$instance_name" "$component"
	done
	if [ "$action" = build ] && is_running "$instance_name"; then
		msg_info "The server still has the old code: 'pgdev restart $instance_name'."
	fi
}

# Usage: cmd_test <instance_name> <component>
cmd_test() {
	[ $# -eq 2 ] || die "$(command_usage test)"
	check_instance_exists "$1"
	local component
	component=$(find_component "$1" "$2")
	local script="$INSTANCES_DIR/$1/$component.test.sh"
	[ -f "$script" ] || die "Component '$2' of '$1' has no test script: $script"
	prepare_build "$1"
	bash "$script"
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
	Create|delete [--force] <name>...|Stops and removes instances. Refuses if a source tree has unsaved work.
	Use|list|Lists the instances with their status, port and version.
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
	Build|build <name> [component...] [options]|Compiles and installs components. Configures them first if a setting changed.
	Build|test <name> <component>|Runs the tests of one component.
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
		{printf "  %-44s %s\n", $2, $3}'
	echo ""
	echo "Options of setup, configure, build and test:"
	echo "  -v, -q         Show all output, or only the result (as when not in a terminal). A log is always kept."
	echo "  -j N           Jobs at the same time. --cpus LIST runs on some processors only, as 0-3."
	echo ""
	echo "Build settings are variables, as PG_VERSION, PG_BUILD_TYPE or MOBILITYDB_SRC. They are in pgdev.env"
	echo "of the instance. One given to new, setup, configure or build is saved there:"
	echo "  PG_VERSION=17 pgdev create pg17 base"
	echo ""
	echo "Where [name] is left out, the active instance is meant${PGDEV_INSTANCE:+: $PGDEV_INSTANCE}."
	echo "Templates: $(ls "$CORE_DIR/templates" 2> /dev/null | tr '\n' ' ')"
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
		test|psql|exec|env|logs|conf)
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
