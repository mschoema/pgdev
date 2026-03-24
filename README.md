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

\~/pgdev/
├── instances/              # User's database instances are created here
│   └── pg18/
│       ├── src/
│       ├── install/
│       ├── data/
│       ├── postgresql.log
│       ├── pgdev.env       # Build configuration (source method, build type, ...)
│       ├── pgdev.conf      # Runtime metadata (port, version)
│       └── ...
│
├── templates/              # User's personal templates
├── blueprints/             # User's personal, reusable blueprint scripts
│
└── .core/                  # The tool's internal installation files (hidden)
    ├── bin/
    │   └── pgdev.sh        # The core logic in a portable bash script
    ├── shell/
    │   └── pgdev.sh.env    # Script to be sourced for bash/zsh
    ├── blueprints/         # Default blueprints shipped with the tool
    └── templates/          # Default templates shipped with the tool
        └── base/

````

### Blueprints, Templates, and Environment Files

Instead of a rigid YAML or TOML file, the build process is defined by
**Blueprints**. A blueprint is a set of simple, executable shell
scripts for a *single component* (like PostgreSQL or an extension).
These scripts map to a component's lifecycle:
* **`.configure.sh`**: Gets the source and runs configuration.
* **`.build.sh`**: Compiles and installs the component.
* **`.test.sh`**: Runs the component's test suite.

Blueprints read their configuration from environment variables
(e.g., `PG_BUILD_TYPE`, `PG_SOURCE_METHOD`). This keeps each
blueprint as a single, unified script that handles multiple build
scenarios without duplicating files.

A **Template** is a directory containing symlinks to blueprints and a
**`pgdev.env`** file that provides default values for the environment
variables. For example, the `base_git` template sets
`PG_SOURCE_METHOD=worktree` while the `base` template sets
`PG_SOURCE_METHOD=tarball` — both use the same underlying blueprint.

When `pgdev setup` runs, it sources the instance's `pgdev.env` to set
defaults, then runs the blueprint scripts. Environment variables passed
on the command line always take precedence over `pgdev.env` defaults.
After setup, the resolved configuration is persisted back to
`pgdev.env`, so subsequent commands (like `pgdev build`) use the same
settings without requiring the user to re-specify them.

The following templates are shipped with the tool:

| Template | Components | Defaults |
|---|---|---|
| `base` | PostgreSQL | tarball, autotools, release |
| `base_meson` | PostgreSQL | tarball, meson, release |
| `base_git` | PostgreSQL | git worktree, autotools, release |
| `postgis` | PostgreSQL + PostGIS | tarball, meson, release |
| `mobilitydb` | PostgreSQL + PostGIS + MobilityDB | tarball, autotools, release |

Any template's defaults can be overridden at create time via
environment variables. For example, to create a debug build from git
using the meson build system:

```bash
PG_BUILD_TYPE=debug PG_BUILD_SYSTEM=meson PG_GIT_REF=master pgdev create pg-dev base_git
```

(TODO) The tool also supports a **blueprint override system**. When you use a
template, **`pgdev`** will first look for templates in your personal
`~/pgdev/templates/` directory before falling back to the default
templates shipped with the tool in `~/pgdev/.core/templates/`.

## Installation

Installation is a two-step process: first install the core tool, then
configure your shell for seamless integration.

### Step 1: Install the Core Tool

Clone the repository and run the installer script. This will create the
`~/pgdev/.core` directory and copy the necessary files into it.

```bash
gh repo clone mschoema/pgdev
cd pgdev
./install.sh
```

NOTE: The install script above has not been implemented yet. For now,
manually symlink the cloned repo to `~/pgdev/.core`.

```bash
ln -s PATH_TO_PGDEV_GIT_REPO $HOME/pgdev/.core
```

### Step 2: Configure Shell Integration

To enable features like the `pgdev switch` command, you need to
integrate the tool with your shell.

#### For `fish` Users (Recommended)

The best experience for `fish` users is via a Fisher plugin. After
running the main `install.sh` script, install the plugin. The plugin
will automatically check that the core tool is installed.

```fish
# First, ensure you've run ./install.sh from the main repo
fisher install mschoema/pgdev-fish
```

#### For `bash` & `zsh` Users (TODO, this is not implemented yet)

For `bash` and `zsh`, add the following line to your startup file
(`.bashrc` for bash, `.zshrc` for zsh).

```bash
# Add this line to your ~/.bashrc or ~/.zshrc
source "$HOME/pgdev/.core/shell/pgdev.sh.env"
```

After updating your shell file, open a new terminal to start using `pgdev`.

## Command Reference

### Instance Creation & Setup

  * **`pgdev create <name> <template_name>`**: All-in-one: scaffolds, builds, and starts an instance.
  * **`pgdev new <name> <template_name>`**: Scaffolds a new instance directory from a template, but does *not* build it.
  * **`pgdev setup <name>`**: Runs the full `configure` and `build` chain for a scaffolded instance.
  * **`pgdev init <name>`**: Initializes and configures the cluster for a new instance.
  * **`pgdev delete <name>`**: Stops and completely removes an instance directory.

### Daily Management

  * **`pgdev list`**: Lists all instances, their status, port, and PostgreSQL version.
  * **`pgdev start [name]`**: Starts a stopped Postgres instance. Uses the active instance if `<name>` is omitted.
  * **`pgdev stop [name]`**: Stops a running Postgres instance.
  * **`pgdev restart [name]`**: Restarts an instance.
  * **`pgdev status [name]`**: Checks the status of an instance.

### Shell Environment

  * **`pgdev switch <name|default|off>`**: Activates an instance for the current shell session by setting `PATH`, `PGDATA`, etc.
  * **`pgdev default <name>`**: Sets an instance as the default for all new shell sessions.

### Development & Interaction

  * **`pgdev configure <name> <component>`**: (Re-)configures a single component within an instance.
  * **`pgdev build <name> <component>`**: (Re-)compiles a single component within an instance.
  * **`pgdev test <name> <component>`**: Runs the test suite for a single component.
  * **`pgdev psql [name]`**: Connects to the instance using `psql`.
  * **`pgdev logs [name]`**: Tails the main log file for the instance.
  * **`pgdev conf [name]`**: Opens postgresql.conf for the instance using the user's default editor.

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
    # Switched to pgdev instance: mobility-dev
    ```

5.  **Edit extension code and quickly recompile just that component.**

    ```bash
    # (Make code changes in ~/pgdev/instances/mobility-dev/src/MobilityDB-...)
    pgdev build mobility-dev mobilitydb
    pgdev restart
    ```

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

The PostgreSQL blueprint is controlled by the following environment
variables. These can be set on the command line at create time, or
edited in an instance's `pgdev.env` file after creation.

| Variable | Default | Description |
|---|---|---|
| `PG_SOURCE_METHOD` | `tarball` | `tarball`, `worktree`, or `clone` |
| `PG_BUILD_SYSTEM` | `autotools` | `autotools` or `meson` |
| `PG_BUILD_TYPE` | `release` | `release` or `debug` (enables `-O0 -g3`, `--enable-debug`, `--enable-cassert`) |
| `PG_VERSION` | `18.1` | PostgreSQL version (for tarball source) |
| `PG_GIT_REF` | `master` | Branch, tag, or commit (for git source) |
| `PG_GIT_REPO` | `~/git/postgres` | Path to local repository (for worktree source) |
| `PG_GIT_UPSTREAM` | `git.postgresql.org` | Remote URL (for clone source) |

### Instance Files

  * **`pgdev.env`**: Shell-sourceable file containing the instance's
    build configuration. Created at scaffold time from the template's
    defaults, then updated with the resolved values after setup.
    Variables use the `${VAR:-default}` pattern, so environment
    variables passed on the command line always take precedence. You can
    edit this file directly to change an instance's configuration
    before rebuilding.

  * **`pgdev.conf`**: Auto-generated after a successful build (e.g.,
    `~/pgdev/instances/pg18/pgdev.conf`). Stores runtime metadata,
    primarily the **port** number and the PostgreSQL **version** string.

  * **`pgdev.manifest`**: Communication channel between blueprints
    during the build process. Allows blueprints to declare runtime
    requirements. For example, the MobilityDB blueprint writes
    `requires_preload=postgis-3` to the manifest. The `pgdev create`
    command reads this file and automatically configures
    `shared_preload_libraries` in `postgresql.conf`.

## Uninstalling

To uninstall `pgdev`, you must remove the installed files and undo the shell integration.

1.  **Remove the core installation.**
    ```bash
    rm -rf ~/pgdev/.core
    ```
2.  **Remove the shell integration.**
      * For `fish` users: `fisher remove mschoema/pgdev-fish`.
      * For `bash`/`zsh` users: Remove the `source` line from your `.bashrc` or `.zshrc`.
3.  **Remove your blueprints and templates (optional).**
    ```bash
    rm -rf ~/pgdev/blueprints
    rm -rf ~/pgdev/templates
    ```

**Important**: This process does **not** touch your instance data located in `~/pgdev/instances/`. You must delete those directories manually if you no longer need them.
