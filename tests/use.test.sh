# Using an instance from any shell
succeeds "create" pgdev create a pg -- --no-sync
pgdev new nocluster pg > /dev/null
port=$(sed -n 's/^port=//p' "$instances/a/pgdev.conf")
export PGPORT=1 PGDATA=/nowhere PGHOST=nohost PGDEV_INSTANCE=nocluster   # of another instance

succeeds "psql" pgdev psql a -XAtc "select current_setting('port'), current_database()"
is "psql" "$out" "$port|postgres"
succeeds "psql on another database" pgdev psql a -XAt -d template1 -c "select current_database()"
is "psql on another database" "$out" template1
refuses "psql without a cluster" pgdev psql -c "select 1"
has "psql without a cluster" "pgdev setup nocluster"
PGDEV_INSTANCE=a succeeds "psql of the active instance" pgdev psql -XAtc "select 1"
is "psql of the active instance" "$out" 1

succeeds "exec" pgdev exec a sh -c 'pg_config --bindir; psql -XAtc "show port"; echo "$PGDATA"; "$PG_CONFIG" --bindir'
is "exec" "$(echo $out)" "$instances/a/install/bin $port $instances/a/data $instances/a/install/bin"
refuses "exec gives the exit code" pgdev exec a -- sh -c 'exit 3'
out=$(eval "$(pgdev env a)"; psql -d postgres -XAtc 'show port'; command -v psql)
is "env" "$(echo $out)" "$port $instances/a/install/bin/psql"

succeeds "conf" pgdev conf a shared_buffers=16MB "cluster_name=it's"
succeeds "restart" pgdev restart a
succeeds "conf shows" pgdev conf a shared_buffers cluster_name
is "conf shows" "$(echo $out)" "16MB it's"
is "conf in the server" "$(pgdev psql a -XAtc 'show shared_buffers')" 16MB
refuses "conf with a mistake" pgdev conf a shared_buffers=lots
has "conf with a mistake" "server.conf"
pgdev conf a shared_buffers=24MB > /dev/null
pgdev reinit a > /dev/null 2>&1
is "conf after reinit" "$(pgdev psql a -XAtc 'show shared_buffers')" 24MB
succeeds "conf of the port" pgdev conf a port=$((port + 7))
succeeds "restart on another port" pgdev restart a
is "port" "$(pgdev psql a -XAtc 'show port')" $((port + 7))

succeeds "logs" pgdev logs a -n 3
is "logs" "$(echo "$out" | wc -l)" 3
succeeds "stop" pgdev stop a
echo "nonsense" >> "$instances/a/data/pg_hba.conf"; echo "junk junk" >> "$instances/a/data/postgresql.conf"
refuses "start with a mistake" pgdev start a
has "start says why" "unrecognized configuration parameter"
lacks "start says why" "database system is ready"
succeeds "help of psql" pgdev psql --help
has "help of psql" "Usage: pgdev psql"

succeeds "help of a command" pgdev delete --help
has "help of a command" "Usage: pgdev delete"
refuses "unknown command" pgdev frobnicate
is "no colors in a pipe" "$(pgdev help | grep -c "$(printf '\033')")" 0

# install.sh: links, and never over another checkout
export PGDEV_ROOT="$root/other" PGDEV_BIN_DIR="$root/bin"
succeeds "install" "$repo/install.sh"
succeeds "install twice" "$repo/install.sh"
CLAUDE_CONFIG_DIR="$root/claude" succeeds "install the skill" "$repo/install.sh" --skill
is "the skill" "$(sed -n 's/^name: //p' "$root/claude/skills/pgdev/SKILL.md")" pgdev
succeeds "the installed command" "$root/bin/pgdev" list
ln -sfn /elsewhere "$root/other/.core"
refuses "install over another checkout" "$repo/install.sh"
succeeds "install --force" "$repo/install.sh" --force
export PGDEV_ROOT="$root/pgdev"
