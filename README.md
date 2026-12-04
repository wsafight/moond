# moond

**English** | [简体中文](./README.zh-CN.md)

A lightweight native process manager (Daemon & Cluster Supervisor) built for the [MoonBit](https://www.moonbitlang.com/) ecosystem.

Built on MoonBit's standard library `moonbitlang/core/async` and Native backend, `moond` compiles to a **single zero-dependency native binary** that supervises multi-instance services with exponential backoff restarts, rolling reloads, dynamic scaling, live RSS/CPU metrics, log rotation, Bearer-token authenticated control APIs, and state persistence.

## Features

- **Single-Binary Architecture**: One executable serves as both the CLI client and the detached background daemon (`moond daemon`), auto-spawned on first `moond start` with lock-file protection.
- **Multi-Instance Supervision, Rolling Reload & Scaling**: Launch multiple workers with `-i <n>`, perform zero-downtime rolling updates with `moond reload <name>`, dynamically scale with `moond scale <name> <n>`, and automatically receive `MOOND_APP_NAME`, `MOOND_INSTANCE_ID`, and `MOOND_INSTANCES`.
- **Min-Uptime Reset & Exponential Backoff**: Supports `--min-uptime` (resets consecutive crash counter once stable), `--restart-delay`, and `--max-restarts`, with process-group cleanup on stop to avoid orphan child processes.
- **Live Metrics & Ops Tooling**: `moond ls` reports per-worker RSS memory and uptime; supports `moond ls --json`, `moond describe <name>`, and `moond startup [systemd|launchd]` boot templates.
- **Token-Authenticated Control Plane**: Generates a `0600` random Bearer token at `MOOND_HOME/token`; all local HTTP control endpoints (except `/health`) require `Authorization: Bearer <token>`.
- **Declarative Config Lifecycle & State Recovery**: Run `start`, `apply` (`startOrReload`), `reload`, `restart`, `stop`, and `delete` directly on `moond.json` with `--only <name>` and `--env <profile>` (`env_<profile>` overrides), plus `moond save` / `moond resurrect`.
- **File Watching Auto-Reload (`--watch`)**: Watch files or directories (`--watch`, `--ignore-watch`, `--watch-delay`) and trigger debounced rolling reloads automatically when artifacts or code change.
- **Incremental Log Follow & Runtime Rotation**: `moond logs <name> -f` tails logs incrementally by byte offset, with `moond flush [name]` and background copytruncate rotation at `--max-log-bytes`.

## Quick Start

### Requirements

- Latest MoonBit toolchain with `moonbitlang/core/async` (verified on `moon 0.1.20261126`)
- Native C compiler (macOS / Linux)

### Build

```bash
moon build --target native
# Binary: _build/native/debug/build/main/main.exe
```

### Basic Usage

```bash
BIN=./_build/native/debug/build/main/main.exe

# Start 2 instances with custom env vars (auto-starts detached daemon)
$BIN start --name demo -i 2 -e PORT=8080 -- /bin/sh -c 'echo "worker $MOOND_INSTANCE_ID/$MOOND_INSTANCES"; sleep 60'

# List managed processes (table or JSON) & inspect details
$BIN ls
$BIN ls --json
$BIN describe demo

# Rolling reload & dynamic scaling
$BIN reload demo --wait-ms 500
$BIN scale demo 4

# View, follow, or flush logs
$BIN logs demo -n 20
$BIN logs demo -f
$BIN flush demo

# Restart / stop / delete an app
$BIN restart demo
$BIN stop demo
$BIN delete demo

# Persist & restore state, or generate startup template
$BIN save
$BIN kill
$BIN resurrect
$BIN startup systemd   # or launchd
```

### Declarative Config (`moond.json`)

```json
{
  "apps": [
    {
      "name": "api",
      "cmd": "./my-moonbit-api",
      "args": ["--port", "8080"],
      "cwd": ".",
      "env": { "APP_ENV": "prod" },
      "instances": 4,
      "max_restarts": 15,
      "restart_delay_ms": 1000,
      "min_uptime_ms": 10000,
      "max_log_bytes": 10485760
    }
  ]
}
```

```bash
# Start all apps or a single app with an environment profile
$BIN start moond.json --only api --env production

# Idempotent deploy: start missing apps, rolling-reload running ones (alias: startOrReload)
$BIN apply moond.json --env production

# Operate full lifecycle directly on config file
$BIN reload moond.json --only api
$BIN stop moond.json
$BIN delete moond.json
```

### Environment Variables

| Variable | Default | Description |
| --- | --- | --- |
| `MOOND_HOME` | `~/.moond` | Stores `token`, `state.json`, `daemon.pid`, `daemon.lock`, and `logs/` |
| `MOOND_PORT` | `19876` | Local HTTP control plane port (bound to `127.0.0.1`) |

## Project Structure

```text
.
├── moon.mod                # MoonBit module config (preferred_target = "native")
├── src/
│   ├── sys/                # Thin C FFI layer (setsid, getpid, kill_group, RSS & CPU metrics)
│   ├── protocol/           # CLI <-> Daemon protocol, paths, and config models
│   ├── daemon/             # Supervisor, rolling reload, scaling, log rotation, HTTP control API
│   └── main/               # Single-binary CLI entrypoint
├── examples/http-cluster/  # Multi-instance MoonBit HTTP server example
├── test_e2e.sh             # End-to-end integration test suite
├── site/                   # Astro website & docs (English default + /zh/, GitHub Pages)
└── .github/workflows/      # CI, Release, and GitHub Pages workflows
```

## Running Tests

```bash
# MoonBit unit tests
moon test --target native

# End-to-end integration tests
bash test_e2e.sh
```

## Website & Documentation

Full documentation (Getting Started, CLI & Config Reference, Architecture, and Positioning) lives in [`site/`](./site/), built with Astro (English default with Chinese under `/zh/`):

```bash
cd site
pnpm install
pnpm run dev
```

## License

MIT
