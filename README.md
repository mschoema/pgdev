# pgdev - PostgreSQL Development Environment Manager

A command-line tool for creating, managing, and interacting with
multiple, isolated PostgreSQL development environments built from source.

## Introduction

**`pgdev`** is a tool designed to simplify the workflow of developers
working on PostgreSQL core or extensions. It automates the entire
process of setting up a development environment, from downloading and
compiling source code to initializing and running the database cluster.

The core philosophy of **`pgdev`** is to provide a flexible and powerful
build system without a rigid configuration framework. It uses simple,
executable shell scripts (`Blueprints`) and a self-contained directory
structure, giving you full control over the build process while
automating the tedious aspects of environment management.

## Core Concepts

The tool is built on a few simple but powerful concepts: a self-contained
directory structure, and a build system based on Blueprints and Templates.

### Directory Structure

**`pgdev`** uses a monolithic directory structure, keeping all tool files
and user-generated instances under a single `~/pgdev` directory. This
makes it easy to find all related files and manage the installation.

```
~/pgdev/
├── instances/              # Your database instances
│   └── pg18/
│       ├── pgdev.components   # Its components, in the order they are built
│       ├── pgdev.env          # Build settings (source method, build type, ...)
│       ├── src/               # Sources: release tarballs, git worktrees, clones
│       ├── install/           # What is installed
│       ├── data/              # The cluster
│       ├── server.conf        # Server settings, included by postgresql.conf
│       ├── postgresql.log
│       ├── logs/              # Output of the configure and build scripts
│       ├── test-runs/         # Results of 'pgdev test', one directory for each run
│       ├── state/             # What was built, from which commit
│       └── pgdev.conf         # Port, version and arguments of initdb
├── blueprints/             # Your own blueprints (optional)
├── templates/              # Your own templates (optional)
└── .core -> a checkout of this repository
```

### Blueprints, Templates, and Environment Files

Instead of a rigid YAML or TOML file, the build process is defined by
**Blueprints**. A blueprint is a set of simple, executable shell
scripts for a *single component* (like PostgreSQL or an extension).
These scripts map to a component's lifecycle:
* **`.configure.sh`**: Gets the source and runs configuration.
* **`.build.sh`**: Compiles and installs the component.
* **`.test.sh`**: Runs the component's test suite.
* **`.clean.sh`**: Removes what was compiled, for `pgdev build --clean`.

The blueprints that come with the tool are `postgres`, `postgis`, `mobilitydb`,
`h3`, `h3pg`, `pointcloud` and `mest`. Each one lists its settings at the top.
`lib/blueprint.sh` has functions for your own: getting a release or a git
worktree, asking for a preloaded library, and so on.

Blueprints read their configuration from environment variables
(e.g., `PG_BUILD_TYPE`, `PG_SOURCE_METHOD`). This keeps each
blueprint as a single, unified script that handles multiple build
scenarios without duplicating files.

All instances use the same scripts, so an improvement of a blueprint
reaches them with their next build. When an instance needs something that is
not a setting, give it a script of its own:

```bash
pgdev scripts pg18 postgres configure --own   # ~/pgdev/instances/pg18/postgres.configure.sh
pgdev scripts pg18                            # which scripts does it use?
pgdev scripts pg18 postgres --shared          # back to the shared ones
```

`pgdev settings pg18` lists the settings of an instance with their values, and
`pgdev settings --template mobilitydb` those of a template. pgdev warns when a
variable looks like a setting but is none, as `PG_BUILD_TPYE`, or when no
component of the instance uses it.

A blueprint in `~/pgdev/blueprints/` goes before the one of the tool with the
same name.

A **Template** is a directory with a **`pgdev.components`** file, which lists
the components in the order they are built, and a **`pgdev.env`** file that
provides default values for the settings. It can have scripts too, which each
instance then gets as its own. For example, the `base_git` template sets
`PG_SOURCE_METHOD=worktree` while the `base` template sets
`PG_SOURCE_METHOD=tarball` — both use the same underlying blueprint.

A setting that you give in the environment goes before the one in
`pgdev.env`, and is saved there by `new`, `setup`, `configure` and `build`,
so the next command uses it again. Any variable that a script reads as
`${NAME:-default}` is a setting. When one that a component uses has changed,
`pgdev build` configures that component again before it builds.

The following templates are shipped with the tool:

| Template | Components | Defaults |
|---|---|---|
| `base` | PostgreSQL | tarball, autotools, release |
| `base_meson` | PostgreSQL | tarball, meson, release |
| `base_git` | PostgreSQL | git worktree, autotools, release |
| `postgis` | PostgreSQL + PostGIS | tarball, meson, release |
| `mobilitydb` | PostgreSQL + PostGIS + MobilityDB | tarball, autotools, release |
| `mobilitydb_all` | those + H3, h3-pg, pgPointCloud | with LLVM and every optional module of MobilityDB |
| `mobilitydb_mest` | those + mest | with assertions, compiled with `-O2` |

MobilityDB is built from `MOBILITYDB_SRC`, such as a git worktree. Without it,
from `~/git/mobilitydb` if that exists, or else from a release.

Any template's defaults can be overridden at create time via
environment variables. For example, to create a debug build from git
using the meson build system:

```bash
PG_BUILD_TYPE=debug PG_BUILD_SYSTEM=meson PG_GIT_REF=master pgdev create pg-dev base_git
```

Your own templates go in `~/pgdev/templates/<name>/`, which is searched
before the templates of the tool.

## Installation

### Step 1: Install the Core Tool

```bash
gh repo clone mschoema/pgdev
cd pgdev
./install.sh
```

This makes two links to the checkout, so an update is a `git pull`:
`~/pgdev/.core`, and `~/.local/bin/pgdev`, which gives every shell, script and
program the command. Nothing that exists is replaced, unless it is a link and
you give `--force`.

`./install.sh --skill` also installs the skill in `skills/pgdev`, which
explains the tool to Claude Code. For another agent, link that directory where
it looks for skills.

### Step 2: Configure Shell Integration

`pgdev switch` activates an instance in the current shell, for which it needs
the help of the shell.

#### For `fish` Users (Recommended)

The Fisher plugin has `pgdev switch`, activates the default instance in new
shells, and completes commands, instances and components.

```fish
fisher install mschoema/pgdev-fish
```

#### For `bash` and `zsh` Users

`pgdev env` prints what activates an instance:

```bash
eval "$(pgdev env pg18)"
```

## Command Reference

`pgdev help` lists the commands, `pgdev <command> --help` explains one. Where
`[name]` is optional, the active instance is meant.

### Instance Creation & Setup

  * **`pgdev create <name> <template> [-- initdb args]`**: All of the next three, and starts the server.
  * **`pgdev new <name> <template>`**: Makes the directory of an instance from a template.
  * **`pgdev setup <name>`**: Configures and builds all components.
  * **`pgdev init <name> [-- initdb args]`**: Creates the cluster and chooses a free port.
  * **`pgdev reinit [name] [-- initdb args]`**: Wipes the cluster and creates it again, with the same port, server settings and arguments of initdb. New arguments replace the old ones, and `--` alone drops them.
  * **`pgdev clone <name> <new> [--with-data]`**: Copies an instance in seconds (Linux only). See below.
  * **`pgdev delete [--force] <name>...`**: Stops and removes instances, with their git worktrees and `pgdev/*` branches. Refuses when a source tree has changes or commits that exist nowhere else.

### Daily Management

  * **`pgdev list [--json]`**: Lists the instances with their status, port and version. `broken` means that PostgreSQL does not run any more, usually because an upgrade of the system removed a library.
  * **`pgdev info [name] [--json]`**: Shows the paths, the settings and, for each component, its source, the commit that is installed, and whether the source has changed since, or something was installed without `pgdev build`.
  * **`pgdev start|stop|restart|status [name]`**
  * **`pgdev psql [name] [psql args]`**: Runs `psql`, on the database `postgres` unless one is given.
  * **`pgdev exec <name> <command>`**: Runs any command with the `PATH`, `PGPORT`, `PGDATA`, `PGHOST` and `PG_CONFIG` of an instance.
  * **`pgdev logs [name] [-n lines] [-f]`**: Shows the end of the server log. `-f` follows it.
  * **`pgdev conf [name] [setting[=value]...]`**: Shows or changes server settings: `pgdev conf pg18 work_mem=64MB`. They are kept in `server.conf`. Without a setting, opens `postgresql.conf` in `$EDITOR`.

### Shell Environment

  * **`pgdev switch <name|default|off>`**: Activates an instance for the current shell session by setting `PATH`, `PGDATA`, etc. (fish plugin)
  * **`pgdev env [--fish] [name]`**: Prints what activates an instance, for `eval`.
  * **`pgdev default <name>`**: Sets an instance as the default for all new shell sessions.

### Building and Testing

  * **`pgdev configure <name> [component...]`**: Gets the source of components and configures them.
  * **`pgdev build <name> [component...] [--clean]`**: Compiles and installs components, and configures them first when a setting or a script has changed. `--clean` compiles all of it again.
  * **`pgdev settings <name> [component]`**: Lists the build settings, their values and what they are for. `--template <template>` for those of a template.
  * **`pgdev scripts <name> [component [step]] [--own|--shared]`**: Shows which scripts an instance uses. `--own` gives it a copy of one to change, `--shared` goes back, and keeps the changed one as `.old`.
  * **`pgdev test <name> <component> [--name run] [-- args]`**: Runs the tests of a component. The arguments are those of its test script, e.g. `pgdev test pg18 postgres -- check-world`.

Without a component, `configure` and `build` take all of them in order. In a
terminal the output is shown; elsewhere only the result, and the errors if it
fails. `-v` and `-q` choose, and a log is always kept. `-j N` sets the number
of jobs and `--cpus 0-3` the processors.

If `ccache` is installed it is used, also between instances, so a second
instance of the same version takes much less time. `PGDEV_CCACHE=no` turns it
off.

## Example Workflows

### From a release tarball

1.  **Create your main work instance and set it as the default.**

    ```bash
    pgdev create pg18 base
    pgdev default pg18
    ```

2.  **Open a new terminal.** Your default instance is automatically active.

    ```bash
    # No 'switch' needed! The prompt might even show the active instance.
    psql -c "SELECT version();"
    # version
    # ----------------------------------------------------
    # PostgreSQL 18.0 ...
    ```

3.  **Create a separate instance to work on an extension.**

    ```bash
    pgdev create mobility-dev mobilitydb
    ```

4.  **Switch to the new instance for your current session.**

    ```bash
    pgdev switch mobility-dev
    ```

5.  **Edit extension code and quickly recompile just that component.**

    ```bash
    # (Make code changes in ~/git/mobilitydb, or where MOBILITYDB_SRC says)
    pgdev build mobility-dev mobilitydb
    pgdev restart
    ```

### Trying a branch in a copy

`pgdev clone` makes an instance that is independent of the original: you can
change or delete either. It shares the disk blocks where the file system can
(btrfs, xfs). The cluster is empty, or with `--with-data` a copy of the
original one, whose server may be running. The source and build trees are not
copied: a component is configured the first time you build it in the copy.

```bash
git -C ~/git/mobilitydb worktree add ~/git/mobilitydb-fix fix_branch
pgdev clone mobility-dev try-fix
MOBILITYDB_SRC=~/git/mobilitydb-fix pgdev build try-fix mobilitydb
pgdev test try-fix mobilitydb -- tcbuffer
pgdev delete try-fix
```

### After an upgrade of the system

An upgrade can remove a library that PostgreSQL was built with, as a new
version of ICU does on Fedora. `pgdev list` then says `broken`. A clean build
repairs the instance and keeps its data:

```bash
pgdev build pg18 --clean
pgdev start pg18
```

`make` alone is not enough: it does not notice that a library of the system
has changed.

### From a git repository

The `base_git` template builds PostgreSQL from a git worktree by
default. If no local repository exists at `~/git/postgres`, it falls
back to cloning from the upstream remote.

In worktree mode, a new branch `pgdev/<instance_name>` is created
starting from the given ref. If the ref is a branch with a remote
upstream, the new branch is configured to track the same upstream.
When the instance is deleted with `pgdev delete`, the worktree and
branch are automatically cleaned up.

1.  **Create an instance from a stable branch.**

    ```bash
    PG_GIT_REF=REL_18_STABLE pgdev create pg18-dev base_git
    ```

    This creates a worktree with branch `pgdev/pg18-dev` tracking
    `origin/REL_18_STABLE`. You can commit changes and pull updates
    directly in `~/pgdev/instances/pg18-dev/src/postgresql/`.

2.  **Create a debug build for development.**

    ```bash
    PG_GIT_REF=master PG_BUILD_TYPE=debug pgdev create pg-debug base_git
    ```

3.  **Create an instance from a specific release tag.**

    ```bash
    PG_GIT_REF=REL_18_1 pgdev create pg18_1 base_git
    ```

4.  **Force a full clone instead of a worktree.**

    ```bash
    PG_SOURCE_METHOD=clone PG_GIT_REF=REL_17_STABLE pgdev create pg17 base_git
    ```

## Advanced Concepts

### Environment Variables

Settings can be given on the command line, or edited in the `pgdev.env` of an
instance. These are for PostgreSQL; `pgdev settings` lists those of the other
components.

| Variable | Default | Description |
|---|---|---|
| `PG_SOURCE_METHOD` | `tarball` | `tarball`, `worktree`, or `clone` |
| `PG_BUILD_SYSTEM` | `autotools` | `autotools` or `meson` |
| `PG_BUILD_TYPE` | `release` | `release` or `debug` (enables `-O0 -g3`, `--enable-debug`, `--enable-cassert`) |
| `PG_VERSION` | `18` | PostgreSQL version (for tarball source): `18.7`, or `18` for its newest release |
| `PG_GIT_REF` | `master` | Branch, tag, or commit (for git source) |
| `PG_GIT_REPO` | `~/git/postgres` | Path to local repository (for worktree source) |
| `PG_GIT_UPSTREAM` | `git.postgresql.org` | Remote URL (for clone source) |
| `PG_CFLAGS` | by build type | Compiler flags, instead of those of the build type |
| `PG_CONFIGURE_ARGS` | | More arguments for `configure` or `meson setup`, e.g. `--with-llvm` |
| `PG_WITH_OPENSSL` | `no` | `yes` for SSL |
| `PG_ENABLE_TAP_TESTS` | `no` | `yes` for the tests in Perl |

### Instance Files

  * **`pgdev.components`**: The names of the components, one on each line, in
    the order they are built. To add one, add its name and run `pgdev build`.
    An instance made before there was such a list has numbered scripts, such
    as `01_postgres.build.sh`, which give the components and the order.

  * **`pgdev.env`**: The build settings, as shell assignments of the form
    `NAME="${NAME:-value}"`, so that the environment goes first. You can edit
    it; comments stay.

  * **`server.conf`**: The port, the preloaded libraries and what
    `pgdev conf` sets. `postgresql.conf` includes it at its end, so these
    settings go before those in that file, and stay after a `pgdev reinit`.

  * **`pgdev.conf`**: Written by `pgdev init`: the port, the version and the
    arguments of initdb.

  * **`pgdev.manifest`**: Lets blueprints declare runtime requirements. The
    MobilityDB blueprint writes `requires_preload=postgis-3` to it, which
    `pgdev init` turns into `shared_preload_libraries`.

## Tests

`tests/run.sh` tests the tool itself in some seconds, in a temporary
directory. It copies a PostgreSQL from one of your instances, or from
`PGDEV_TEST_PG`.

## Uninstalling

To uninstall `pgdev`, you must remove the installed files and undo the shell integration.

1.  **Remove the core installation.**
    ```bash
    rm ~/pgdev/.core ~/.local/bin/pgdev
    rm ~/.claude/skills/pgdev    # if you installed the skill
    ```
2.  **Remove the shell integration.**
      * For `fish` users: `fisher remove mschoema/pgdev-fish`.
3.  **Remove your blueprints and templates (optional).**
    ```bash
    rm -rf ~/pgdev/templates
    ```

**Important**: This process does **not** touch your instance data located in `~/pgdev/instances/`. You must delete those directories manually if you no longer need them.
