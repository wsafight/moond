# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.1] - 2026-12-07

### Fixed
- **Release pipeline**: Dropped the `darwin-x86_64` target that could never build (MoonBit ships no macOS x86_64 toolchain), added the missing `windows-x86_64` release build, and added per-binary smoke tests plus a tag/version consistency check so a mismatched tag fails the release.
- **Checksum verification**: Fixed `scripts/install.sh` silently skipping checksum verification due to a mismatched `sha256sum` output parsing pattern, and added sha256 checksums (auto-updated on release) to `Formula/moond.rb`.
- **Windows `kill_group`**: Fixed `moond_kill_group` reporting success for non-existent or already-exited processes on Windows.
- **Cross-platform tests**: Made supervisor lifecycle tests portable — they no longer depend on `/bin/sleep` or `/bin/true`, which do not exist on Windows.

### Changed
- **Linux release binaries are now statically linked**, so they run on any distribution (including musl-based ones like Alpine) regardless of glibc version.
- Release binaries are stripped and macOS binaries are ad-hoc signed.

## [0.2.0] - 2026-12-05

### Breaking Changes
- Extended `StartRequest`, `AppInfo`, and `InstanceInfo` in `wsafight/moond/protocol` with proxy governance, draining, readiness, alerting, and log compression fields.
- Restricted application names to `[A-Za-z0-9._-]` to prevent log path traversal and selector ambiguity, and rejected unknown CLI flags / invalid numeric values instead of silently falling back to defaults.

### Added
- **Built-in TCP Reverse Proxy & Governance**: Added `--proxy-port`, `--proxy-base-port`, `--proxy-max-conns`, `--proxy-idle-ms`, and `--drain-timeout` (CLI & `moond.json`) for cross-platform multi-instance L4 round-robin load balancing with healthy-instance preference, active connection tracking, graceful connection draining, and automatic `PORT` / `MOOND_WORKER_PORT` injection.
- **Ready Signal, Prometheus Metrics & Alert Hooks**: Added `POST /apps/ready` (`--wait-ready` with `MOOND_READY_URL`/`MOOND_READY_TOKEN`), `GET /metrics` (`moond metrics`), and `--webhook-url` / `--alert-cmd` alert triggers for crash loops, memory restarts, and health failures.
- **Unix Domain Socket & Log Enhancements**: Automatically expose `0600` `~/.moond/moond.sock`, add `moond logs <name:id|all> --grep <kw> --since <ts>` with colored multi-app prefixes and incomplete-line buffering, and add `--log-compress` async `.gz` rotation.
- **Performance & OS-Native Watching**: Added macOS `kqueue` and Linux `inotify` native file-event polling (`--watch`), tiered metric sampling for >16 online instances, and recursive Windows process-tree cleanup.
- **Interactive TUI, Distribution & Ecosystem**: Upgraded `moond monit` to an interactive keyboard-driven TUI (`j/k`, `l`, `r`, `R`, `+`/`-`, `q`), added `moond init` + `schema/moond.schema.json`, `scripts/install.sh`, `Formula/moond.rb`, `moond self-update`, `wsafight/moond/sdk`, and expanded CI/Release matrices to include Windows and multi-arch Linux/macOS targets.

### Fixed
- **Daemon Startup & Concurrency Safety**: Bind the HTTP control-plane port before writing `token` and `daemon.pid`; add per-app `Semaphore` locking across lifecycle mutations; make `save_state` atomic via temporary file rename; use constant-time Bearer token comparison and strict app name validation (`[A-Za-z0-9._-]`).
- **Reliability & Timeouts**: Enforce a 3s timeout on HTTP/TCP health checks, spawn cron/watch reloads asynchronously without blocking background loops, fix copytruncate handling for `--merge-logs`, and capture local time atomically in `src/sys`.
- **CLI Robustness**: Propagate `apply --wait` end-to-end, route CLI errors to `stderr`, validate numeric flags and unknown options, catch HTTP/JSON errors in `ls`/`monit`/`describe`, and canonicalize paths + XML-escape `launchd` plists in `startup`.
- Use absolute GitHub URLs in `README.md` and `README.zh-CN.md` to avoid raw asset encoding issues on `mooncakes.io`.

### Changed
- Upgraded the Astro documentation site with a 3-column docs layout, scroll-spied right-hand table of contents, interactive `proxy` terminal demo, responsive table wrappers, and updated architecture/roadmap guides.
- Added `mooncakes.io` badges, `moon add wsafight/moond` install bar, and links to `README.md`, `README.zh-CN.md`, and the Astro documentation site.

## [0.1.0] - 2026-12-04

Initial public release of `moond` (`wsafight/moond`) — a lightweight native process manager (Daemon & Cluster Supervisor) for the MoonBit ecosystem.

### Added
- **Single-Binary Architecture**: Unified CLI client and detached background daemon (`moond daemon --detach`) built on `moonbitlang/core/async` and Native backend, with lock-file protection and `0600` Bearer-token control plane authentication.
- **Process Supervision & Self-Healing**:
  - Multi-instance supervision (`-i <n>`) with automatic `MOOND_APP_NAME`, `MOOND_INSTANCE_ID`, and `MOOND_INSTANCES` injection.
  - Exponential backoff restarts with `--min-uptime` crash-counter reset, `--max-restarts`, and configurable `--kill-timeout` with process-group cleanup.
  - Memory limit guard (`--max-memory-restart`, e.g. `512M`, `1G`).
  - HTTP and TCP health check probes (`--health-url`, `--health-tcp`, `--health-interval`, `--health-retries`) with readiness-aware rolling reloads and auto-healing.
  - Standard 5-field `--cron-restart` periodic rolling reload scheduler.
- **Zero-Downtime Operations & Declarative Config**:
  - `moond reload <name|name:id|all|config.json>` rolling restarts and `moond scale <name> <n>` dynamic scaling.
  - Full `moond.json` lifecycle support across `start`, `apply` (`startOrReload` with live `env`/`args`/`instances` hot-update), `reload`, `restart`, `stop`, and `delete`, with `--only <name>` and `--env <profile>` (`env_<profile>` overrides).
  - File watching auto-reload (`--watch`, `--ignore-watch`, `--watch-delay`) using 64-bit FNV-1a directory hashing.
  - State persistence (`moond save` / `moond resurrect`) and boot startup templates (`moond startup [systemd|launchd]`).
- **Observability & Logging**:
  - Live per-worker CPU% sampling, RSS memory, and health status in `moond ls`, `moond ls --json`, `moond describe <name>`, and `moond monit` (live ANSI terminal monitor).
  - Tail-window `moond logs <name> -n <lines>`, incremental byte-offset `logs -f`, `flush [name|all]`, streaming multi-archive copytruncate rotation (`--max-log-bytes`, `--log-retain`), `--merge-logs`, and `--time` line timestamps with per-second timestamp caching.
- **Architecture, Examples, Tests & Docs**:
  - Modular 5-package layout (`sys`, `protocol`, `daemon`, `cli`, `main`), all source files under 350 lines.
  - Multi-instance MoonBit HTTP server example (`examples/http-cluster`).
  - 31 MoonBit unit tests (`moon test --target native`) and 26 end-to-end integration tests (`test_e2e.sh`).
  - Bilingual (English default + `/zh/`) Astro documentation website with GitHub Pages, CI, and Release workflows.

[Unreleased]: https://github.com/wsafight/moond/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/wsafight/moond/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/wsafight/moond/releases/tag/v0.1.0
