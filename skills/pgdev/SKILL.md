---
name: pgdev
description: Build, run, copy and test PostgreSQL servers and extensions (PostGIS, MobilityDB, H3, pgPointCloud, mest) from source with the pgdev command. Use whenever a task needs a PostgreSQL server to try SQL on, a build of PostgreSQL or of an extension, a test suite run, another PostgreSQL version, or a throwaway cluster, and whenever a path under ~/pgdev/instances appears. Use it instead of initdb, pg_ctl, a system PostgreSQL or a container.
---

# pgdev

`pgdev` manages PostgreSQL instances built from source. An instance is a directory,
`~/pgdev/instances/<name>`, with its own installation, cluster, port, sources and logs.
Many can run at the same time. `pgdev help` lists all commands, `pgdev <command> --help`
explains one. If `pgdev` is not found, use `~/pgdev/.core/bin/pgdev.sh`.

## Start here

```bash
pgdev list                      # instances, status, port, version (--json)
pgdev info <name>               # paths, settings, and which commit of each component is installed (--json)
```

Status `broken` means that a system upgrade removed a library: `pgdev build <name> --clean`
repairs it and keeps the data.
`no-cluster` needs `pgdev init <name>`.

**Always name the instance.** The shell may have another one active: a bare `psql`,
`pg_config` or `$PGPORT` can belong to an instance that has nothing to do with the task.

## Which command for what

| To | Use |
|---|---|
| run SQL | `pgdev psql <name> -X -c "select 1"`, `-f file.sql`, `-d <database>` |
| run any program with the right PATH and port | `pgdev exec <name> make installcheck` |
| get a server for an experiment | `pgdev clone <name> <new>` (seconds), with `--with-data` for its databases |
| get another version | `PG_VERSION=17 pgdev create <new> <template>` (minutes) |
| build an extension from another source or branch | `MOBILITYDB_SRC=<worktree> pgdev build <name> mobilitydb` |
| compile after a change | `pgdev build <name> <component>`, then `pgdev restart <name>` |
| run tests | `pgdev test <name> <component> -- <arguments>` |
| change a server setting | `pgdev conf <name> work_mem=64MB`, then restart if it says so |
| see why a query or a start failed | `pgdev logs <name> -n 100` |
| start from an empty cluster | `pgdev reinit <name>` (wipes all its databases) |
| clean up | `pgdev delete <name>` |

Templates: `base` (PostgreSQL), `base_git` (from a worktree of ~/git/postgres, to change
PostgreSQL itself), `base_meson`, `postgis`, `mobilitydb`, `mobilitydb_all` (every optional
module) and `mobilitydb_mest` (that, with mest and assertions).

## Working rules

1. **Do not change an instance that you did not make** if others may use it. Another
   session can depend on its server and its build. Clone it, and work in the clone.
2. **Build before you test.** Tests load the *installed* extension, not the source.
   `pgdev info` says `NOT UP TO DATE` when the source changed after the build, and
   `pgdev test` warns about it. A running server needs a restart to load a new library
   that is preloaded.
3. **Do not `cd` into an instance and run make or the scripts by hand.** pgdev then does not
   know what was built, and the settings are missing. `INSTALLED BY HAND` in `pgdev info` means
   that someone did: nobody knows which code that component is, until the next `pgdev build`.
4. **Settings stay.** A variable given to `new`, `setup`, `configure` or `build` is saved in
   `pgdev.env`, and the next command uses it again. A `[WARNING]` that a variable is not a
   setting or does nothing means that the build is not what you wanted. Do not export such variables: they
   would change the next instance too.
5. **Everything goes in the instance**: tests in `test-runs/<run>`, build logs in `logs/`.
   Not in /tmp, which can be in memory.
6. **Delete what you made** when the task is done, and tell the user about instances you
   leave. `delete` refuses when a source tree has changes or commits that are nowhere
   else. Look at them and tell the user: use `--force` only if they agree.

## Reading the output

Outside of a terminal a build prints one line for each step with the time and the log, and
on failure the lines with errors. There is no need to redirect or to use `tail`. Builds take
from seconds to some minutes, so run a `create` in the background. `-j N` limits the jobs and
`--cpus 0-3` the processors, for when several things run at the same time.

## Testing a change of MobilityDB

```bash
git -C ~/git/mobilitydb worktree add <dir> <branch>
pgdev clone mobilitydb-pg18 try-x
MOBILITYDB_SRC=<dir> pgdev build try-x mobilitydb
pgdev test try-x mobilitydb -- tcbuffer      # a regular expression; without it, all tests
pgdev restart try-x && pgdev psql try-x -c "create extension mobilitydb cascade"
pgdev delete try-x
```

After an edit in the worktree only the `build` and `test` lines are needed. To test on several
versions, do the same with a clone of an instance of each, at the same time, with `--cpus`.

## Changing how something is built

First look for a setting: `pgdev settings <name> [component]` lists them with their values and
meaning (`--template <template>` before there is an instance). Most components have one for more
arguments, such as `PG_CONFIGURE_ARGS="--with-llvm"` or `MOBILITYDB_CMAKE_ARGS=-DALL=ON`.

If there is none, give the instance a script of its own with
`pgdev scripts <name> <component> <configure|build|test|clean> --own` and change that file. **Do
not edit `~/pgdev/.core/blueprints/`**: all instances use those scripts. `pgdev scripts <name>`
shows which are used, and `--shared` goes back.

To add a component, add its name to `pgdev.components` in the instance. A new one is
`<component>.configure.sh`, `.build.sh`, `.test.sh` and `.clean.sh`, in the instance or in
`~/pgdev/blueprints/`. `~/pgdev/.core/lib/blueprint.sh` has functions for them. Read every
setting as `${NAME:-default}`: that is how pgdev finds and saves it. Call
`report_source <directory>` in the configure script, so that `pgdev info` can tell which
commit was built.
