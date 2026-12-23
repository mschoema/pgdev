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

# Finds the next available TCP port, starting from 5432: one that no instance
# has, running or not, and that no other server uses now.
find_available_port() {
	local used_ports port=5432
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

# Creates the cluster of an instance that has its port: initdb, then the
# settings pgdev is responsible for.
# Usage: create_cluster <instance_name> [initdb args]
create_cluster() {
	local instance_dir="$INSTANCES_DIR/$1" port
	port=$(get_instance_config "$1" port)
	shift

	msg_info "Initializing database cluster..."
	"$instance_dir/install/bin/initdb" -D "$instance_dir/data" --no-locale -E UTF8 "$@"

	local postgresql_conf="$instance_dir/data/postgresql.conf"
	echo "port = $port" >> "$postgresql_conf"

	# The libraries that components need preloaded, each once
	local preload_libs
	preload_libs=$(sed -n 's/^requires_preload=//p' "$instance_dir/pgdev.manifest" 2> /dev/null | awk '!seen[$0]++' | paste -sd, - || true)
	if [ -n "$preload_libs" ]; then
		msg_info "Configuring shared_preload_libraries: $preload_libs"
		echo "shared_preload_libraries = '$preload_libs'" >> "$postgresql_conf"
	fi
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

# Writes the resolved environment variables to an instance's pgdev.env file.
# Uses the ${VAR:-default} pattern so that user env vars always take precedence.
_write_env_file() {
	local env_file=$1
	cat > "$env_file" <<-EOF
	PG_SOURCE_METHOD="\${PG_SOURCE_METHOD:-${PG_SOURCE_METHOD:-tarball}}"
	PG_BUILD_SYSTEM="\${PG_BUILD_SYSTEM:-${PG_BUILD_SYSTEM:-autotools}}"
	PG_BUILD_TYPE="\${PG_BUILD_TYPE:-${PG_BUILD_TYPE:-release}}"
	PG_VERSION="\${PG_VERSION:-${PG_VERSION:-18.1}}"
	PG_GIT_REF="\${PG_GIT_REF:-${PG_GIT_REF:-master}}"
	PG_GIT_REPO="\${PG_GIT_REPO:-${PG_GIT_REPO:-\$HOME/git/postgres}}"
	PG_GIT_UPSTREAM="\${PG_GIT_UPSTREAM:-${PG_GIT_UPSTREAM:-https://git.postgresql.org/git/postgresql.git}}"
	PG_WITH_OPENSSL="\${PG_WITH_OPENSSL:-${PG_WITH_OPENSSL:-no}}"
	PG_ENABLE_TAP_TESTS="\${PG_ENABLE_TAP_TESTS:-${PG_ENABLE_TAP_TESTS:-no}}"
	EOF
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
	msg_info "Instance scaffolding complete at: $instance_dir"
}

cmd_setup() {
	if [ $# -ne 1 ]; then
		msg_error "Usage: pgdev setup <instance_name>"
		return 1
	fi
	local instance_name=$1
	check_instance_exists "$instance_name"
	local instance_dir="$INSTANCES_DIR/$instance_name"

	msg_info "Beginning setup for instance '$instance_name'..."

	# Export environment variables for the blueprint scripts to use.
	export PGDEV_INSTANCE_DIR="$instance_dir"
	export PGDEV_INSTALL_DIR="$instance_dir/install"
	export PGDEV_SRC_DIR="$instance_dir/src"
	mkdir -p "$PGDEV_SRC_DIR"

	# Source the instance's environment file (env vars from the user take precedence).
	# set -a ensures sourced variables are exported to child blueprint processes.
	local env_file="$instance_dir/pgdev.env"
	if [ -f "$env_file" ]; then
		set -a
		source "$env_file"
		set +a
	fi

	# Persist the resolved configuration for future builds.
	_write_env_file "$env_file"

	# Find and run the blueprint scripts in numerical order.
	# Using find is more robust than parsing ls.
	local components=$(find "$instance_dir" -maxdepth 1 -name "*.configure.sh" | sort)
	if [ -z "$components" ]; then
		msg_error "No '.configure.sh' blueprint scripts found in instance directory."
		return 1
	fi

	for configure_script in $components; do
		local base_name=$(basename "$configure_script" .configure.sh)
		local build_script="$instance_dir/$base_name.build.sh"

		if [ ! -f "$build_script" ]; then
			msg_error "Build script '$build_script' not found for component '$base_name'."
			return 1
		fi

		msg_info "--- Running component: $base_name ---"

		msg_info "Executing configure script: $configure_script"
		bash "$configure_script"

		msg_info "Executing build script: $build_script"
		bash "$build_script"
	done

	msg_info "Setup for instance '$instance_name' is complete."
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
	cmd_ctl start "$instance_name"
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
	cmd_ctl start "$instance_name"

	local port=$(get_instance_config "$instance_name" "port")
	msg_info "Instance '$instance_name' created and running on port $port."
}

# Stops the server of an instance if it runs.
stop_instance() {
	if is_running "$1"; then
		msg_info "Stopping instance '$1'..."
		"$INSTANCES_DIR/$1/install/bin/pg_ctl" -D "$INSTANCES_DIR/$1/data" stop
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
	if [ $# -eq 0 ]; then
		msg_error "Usage: pgdev <start|stop|restart|status> [instance_name]"
		return 1
	fi
	local action=$1
	shift

	local instance_name=$(get_instance_name "${1-}") || return 1
	local pg_ctl="$INSTANCES_DIR/$instance_name/install/bin/pg_ctl"
	local data_dir="$INSTANCES_DIR/$instance_name/data"

	case "$action" in
		status)
			if "$pg_ctl" -D "$data_dir" status &>/dev/null; then
				local pid_file="$data_dir/postmaster.pid"
				local pid=$(head -n 1 "$pid_file")
				local port=$(get_instance_config "$instance_name" "port")
				msg_info "Instance '$instance_name' is RUNNING on port $port (PID: $pid)."
			else
				msg_info "Instance '$instance_name' is STOPPED."
			fi
			;;

		start)
			if "$pg_ctl" -D "$data_dir" status &>/dev/null; then
				msg_info "Instance '$instance_name' is already running."
				return 0
			fi

			local port=$(get_instance_config "$instance_name" "port")
			local log_file="$INSTANCES_DIR/$instance_name/postgresql.log"

			msg_info "Starting instance '$instance_name' on port $port..."
			"$pg_ctl" -D "$data_dir" -l "$log_file" start
			;;

		stop)
			if ! "$pg_ctl" -D "$data_dir" status &>/dev/null; then
				msg_info "Instance '$instance_name' is not running."
				return 0
			fi

			msg_info "Stopping instance '$instance_name'..."
			"$pg_ctl" -D "$data_dir" stop
			;;

		restart)
			local port=$(get_instance_config "$instance_name" "port")
			local log_file="$INSTANCES_DIR/$instance_name/postgresql.log"

			msg_info "Restarting instance '$instance_name' on port $port..."
			"$pg_ctl" -D "$data_dir" -l "$log_file" restart
			;;

		*)
			msg_error "Internal error: Unknown ctl action '$action'"
			return 1
			;;
	esac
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

cmd_run_component_script() {
	if [ $# -ne 2 ]; then
		msg_error "Usage: pgdev configure <instance_name> <component_script>"
		return 1
	fi
	local instance_name=$1
	local component_script=$2
	check_instance_exists "$instance_name"
	local instance_dir="$INSTANCES_DIR/$instance_name"

	# Export environment variables for the blueprint scripts to use.
	export PGDEV_INSTANCE_DIR="$instance_dir"
	export PGDEV_INSTALL_DIR="$instance_dir/install"
	export PGDEV_SRC_DIR="$instance_dir/src"
	mkdir -p "$PGDEV_SRC_DIR"

	# Source the instance's environment file.
	local env_file="$instance_dir/pgdev.env"
	if [ -f "$env_file" ]; then
		set -a
		source "$env_file"
		set +a
	fi

	if [ ! -f "$instance_dir/$component_script" ]; then
		msg_error "Script '$component_script' not found for instance '$instance_name'."
		return 1
	fi

	bash "$instance_dir/$component_script"
}

cmd_help() {
    # Main header and usage
	echo "pgdev - PostgreSQL Development Environment Manager"
	echo ""
	echo "A tool for creating, managing, and switching between isolated PostgreSQL"
	echo "development environments built from source."
	echo ""
	echo "Usage: pgdev <command> [options]"
	echo ""

    # Using printf for aligned columns. The format string "%-46s %s\n" creates
    # a left-aligned column of 46 characters for the command, followed by the description.

	echo "Instance Creation & Setup:"
	printf "  %-46s %s\n" "create <name> <template_name> [-- initdb args]" "All-in-one: scaffolds, builds, and starts an instance."
	printf "  %-46s %s\n" "new <name> <template_name>" "Scaffolds a new instance directory from a template."
	printf "  %-46s %s\n" "setup <name>" "Runs configure and build for a scaffolded instance."
	printf "  %-46s %s\n" "init <name> [-- initdb args]" "Initializes and configures the cluster for a new instance."
	printf "  %-46s %s\n" "reinit [name] [-- initdb args]" "Wipes and re-initdb's an instance, keeping its port and initdb args."
	printf "  %-46s %s\n" "delete [--force] <name>..." "Stops and completely removes instances. Refuses to lose unsaved work."
	echo ""

	echo "Daily Management:"
	printf "  %-46s %s\n" "list" "Lists all instances, their status, port, and PostgreSQL version."
	printf "  %-46s %s\n" "start [name]" "Starts an instance. Uses active one if name is omitted."
	printf "  %-46s %s\n" "stop [name]" "Stops a running instance."
	printf "  %-46s %s\n" "restart [name]" "Restarts an instance."
	printf "  %-46s %s\n" "status [name]" "Checks the status of an instance."
	echo ""

	echo "Shell Environment:"
	printf "  %-46s %s\n" "switch <name|default|off>" "Activates an instance for the current shell session."
	printf "  %-46s %s\n" "default <name>" "Sets an instance as the default for all new shells."
	echo ""

	echo "Development & Interaction:"
	printf "  %-46s %s\n" "configures <name> <component>" "(Re-)configures a single component within an instance."
	printf "  %-46s %s\n" "build <name> <component>" "(Re-)compiles a single component within an instance."
	printf "  %-46s %s\n" "test <name> <component>" "Runs the test suite for a single component."
	printf "  %-46s %s\n" "psql [name]" "Connects to the instance using psql."
	printf "  %-46s %s\n" "logs [name]" "Tails the main log file for the instance."
	printf "  %-46s %s\n" "conf [name]" "Opens postgresql.conf for the instance using ${EDITOR:-vi}."
	echo ""
}

# --- Main Dispatcher ---
main() {
	# If no command is given, show usage and exit.
	if [[ $# -eq 0 ]]; then
		cmd_help
		exit 1
	fi

	# Get the command and shift the arguments.
	local command="$1"
	shift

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
		configure|build|test)
			cmd_run_component_script "$@"
			;;
		psql|logs|conf)
			"cmd_$command" "$@"
			;;

		# Help
		help|-h|--help)
			cmd_help
			;;
		*)
			echo "Error: Unknown command '$command'" >&2
			cmd_help
			exit 1
			;;
	esac
}

# --- Execute the script ---
# This passes all script arguments to your main function.
main "$@"
