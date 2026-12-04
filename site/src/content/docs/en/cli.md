---
title: CLI & Config Reference
description: Complete reference for moond subcommands, start options, environment variables, and moond.json.
order: 2
section: Guide
---

## Subcommands

| Command | Description |
| --- | --- |
| `moond start [options] <cmd> [args...]` | Start and supervise a single- or multi-instance app |
| `moond start <config.json> [--only <name>] [--env <profile>]` | Batch-start apps from a declarative JSON config file |
| `moond apply <config.json> [--only <name>] [--env <profile>] [--wait <ms>]` | Idempotent deploy: start missing apps, rolling-reload existing ones (alias: `startOrReload`) |
| `moond ls [--json]` / `list` / `status` | List all apps and instances with PID, status, RSS memory, restarts, and uptime; `--json` outputs raw JSON |
| `moond describe <name>` / `info` | Show full config, env vars, watch settings, log paths, and per-instance metrics |
| `moond logs <name> [-n <lines>] [--err] [-f]` | Show or incrementally follow stdout/stderr logs |
| `moond flush [name]` | Truncate logs for one app or all apps |
| `moond restart <name\|config.json> [--only <name>]` | Restart all instances of app(s) |
| `moond reload <name\|config.json> [--only <name>] [--wait <ms>]` | Zero-downtime rolling reload (also accepts `--wait-ms`) |
| `moond scale <name> <instances>` | Dynamically scale worker count up or down |
| `moond stop <name\|config.json> [--only <name>]` | Gracefully stop app(s) (`SIGTERM` + process-group cleanup) |
| `moond delete <name\|config.json> [--only <name>]` / `rm` | Stop and remove app(s) from supervision |
| `moond save` | Persist current app specs to `MOOND_HOME/state.json` |
| `moond resurrect` | Auto-start daemon and restore all apps from `state.json` |
| `moond startup [systemd\|launchd]` | Print a Linux `systemd` or macOS `launchd` startup template |
| `moond kill` | Gracefully stop all apps and shut down the daemon |
| `moond version` | Print current version |

## `start` Options

| Option | Default | Description |
| --- | --- | --- |
| `--name`, `-n <name>` | Command basename | Application name |
| `-i`, `--instances <n>` | `1` | Number of worker instances |
| `-e`, `--env KEY=VAL` | None | Inject custom env var (repeatable) |
| `--cwd <dir>` | Current directory | Working directory for workers |
| `--max-restarts <n>` | `15` | Max consecutive crashes before marking `errored` |
| `--restart-delay <ms>` | `1000` | Base exponential backoff delay (capped at 30s) |
| `--min-uptime <ms>` | `10000` | Stable runtime threshold that resets consecutive crash counter |
| `--max-log-bytes <bytes>` | `10485760` (10MB) | Auto-rotate logs to `.1` on start/restart and during background runtime checks |
| `--watch [path]` | Off | Watch file or directory changes and auto rolling-reload (repeatable; defaults to `cwd`) |
| `--ignore-watch <pattern>` | `.git`, `node_modules`, `.mooncakes` | Ignore matching watch paths (repeatable) |
| `--watch-delay <ms>` | `500` | Debounce delay in ms before triggering auto-reload |
| `--only <name>` | All apps | Filter a single app when running config file commands |

## Injected Worker Environment Variables

`moond` automatically injects these variables into every managed worker:

- `MOOND_APP_NAME`: Application name
- `MOOND_INSTANCE_ID`: Zero-based instance index (`0`, `1`, ...)
- `MOOND_INSTANCES`: Total instance count for the app

## Declarative Config (`moond.json`)

When the sole argument to `moond start` ends with `.json`, `moond` parses it as a batch configuration:

```json
{
  "apps": [
    {
      "name": "api",
      "cmd": "./my-moonbit-api",
      "args": ["--port", "8080"],
      "cwd": ".",
      "env": {
        "APP_ENV": "production"
      },
      "instances": 4,
      "max_restarts": 15,
      "restart_delay_ms": 1000,
      "min_uptime_ms": 10000,
      "max_log_bytes": 10485760
    },
    {
      "name": "worker",
      "cmd": "./my-moonbit-worker",
      "instances": 2
    }
  ]
}
```

## Global Environment Variables

| Variable | Default | Description |
| --- | --- | --- |
| `MOOND_HOME` | `~/.moond` | Data directory storing `token`, `state.json`, `daemon.pid`, `daemon.lock`, and `logs/` |
| `MOOND_PORT` | `19876` | Local HTTP control plane port (bound to `127.0.0.1`) |
