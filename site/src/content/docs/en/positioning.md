---
title: Positioning & Roadmap
description: Why moond exists, platform differences between macOS and Linux, and future directions.
order: 4
section: Design
---

## Why `moond`

**As a focused tool for the MoonBit ecosystem, `moond` makes complete sense; as a general-purpose PM2 replacement, it does not.**

- **Where it fits**: MoonBit currently cannot directly exploit multiple CPU cores within a single process, and the ecosystem lacks a native process manager. `moond` fills the `cluster + PM2` gap for MoonBit services—spawning multiple workers, handling crash restarts, rotating logs, and exposing live metrics in a single zero-dependency native binary.
- **What it intentionally avoids**: General-purpose server process supervision is already well solved by `systemd`, `supervisord`, and container orchestrators. `moond` stays lean and tailored to MoonBit service workflows rather than duplicating every feature of PM2.

## Roadmap

Staying true to a lean, zero-dependency process manager tailored for MoonBit services, progress and upcoming work are organized across **Features**, **Performance**, and **Experience & Ecosystem**:

### Features

**Completed**

- [x] **Single-Binary Daemon & Hardened Control Plane**: Auto-spawns a detached daemon on first `start`, protects against races with a lock file, binds the port before writing credentials, enforces constant-time `0600` Bearer-token auth, and validates app names against path traversal.
- [x] **Multi-Instance Self-Healing & Guards**: Supports `-i <n>`, min-uptime crash resets (`--min-uptime`), exponential backoff, memory limits (`--max-memory-restart`), 5-field `--cron-restart`, and 3s-timeout HTTP/TCP health probes (`--health-url` / `--health-tcp`).
- [x] **Zero-Downtime Operations & Declarative Config**: Rolling reloads (`moond reload`), dynamic scaling (`moond scale`), idempotent hot-updates (`moond apply --env`), targeted `name:id` / `all` controls, and full `moond.json` lifecycle management.
- [x] **Built-in L4 TCP Reverse Proxy (`--proxy-port`)**: Automatically injects `PORT` / `MOOND_WORKER_PORT` per worker and load-balances connections with health-aware round-robin routing and automatic failover.
- [x] **Persistence & Logging**: Atomic `state.json` persistence (`save` / `resurrect`), incremental byte-offset tailing (`logs <name:id> -f`), `--time` line timestamps, and `--merge-logs`.

**Planned**

- [ ] **Graceful Connection Drain & Ready Signal**: Drain in-flight proxy connections before stopping old workers during `reload` and allow workers to signal readiness explicitly for lossless cutovers.
- [ ] **Unix Domain Socket Control Plane**: Add `~/.moond/moond.sock` alongside `127.0.0.1:19876` to eliminate local port collisions and tighten OS-level permissions.
- [ ] **Observability & Alert Hooks**: Expose a Prometheus-compatible `/metrics` endpoint (status, restarts, RSS, CPU%, health) and trigger webhooks or local scripts on crash loops, memory limits, or failed probes.
- [ ] **Log Search & Multi-App Aggregation**: Support `moond logs all -f` with colored app/instance prefixes plus keyword and time-range filtering.

### Performance

**Completed**

- [x] **Atomic Local Time & Per-Second Caching**: Captures local time atomically via a single `localtime_r` call to prevent cross-second tearing, with per-second timestamp caching for `--time` log lines.
- [x] **Process Metrics Caching**: Uses a 50ms per-PID cache around `proc_pidinfo` on macOS so sampling RSS and CPU in the same pass avoids duplicate syscalls.
- [x] **Low-Memory Streaming Log I/O**: Keeps log pipe descriptors open, performs streaming chunked `copytruncate` rotation, and reads `logs -n` via a tail window without loading entire files into memory.
- [x] **Concurrent Scheduling & Fast Change Hashing**: Concurrent batch stops, per-app `Semaphore` locks, non-blocking async cron/watch reloads, and 64-bit FNV-1a directory hashing.

**Planned**

- [ ] **OS-Native File Watching (`kqueue` / `inotify` / `FSEvents`)**: Replace the 500ms directory scan loop with kernel-driven filesystem events for near-zero idle CPU and I/O on large repositories.
- [ ] **TCP Proxy Connection Governance & Buffer Reuse**: Add active connection counters, max-connection limits, idle timeouts, and lower-allocation bidirectional forwarding buffers.
- [ ] **Tiered Metric Sampling & Compressed Rotation**: Use tiered/on-demand snapshots for high instance counts and optional async `.gz` compression for rotated log archives.

### Experience & Ecosystem

**Completed**

- [x] **Cross-Platform Live Monitoring**: Real-time CPU%, RSS memory, and health visibility in `moond ls`, `ls --json`, `describe`, and `moond monit` (macOS / Linux / Windows metrics support).
- [x] **System Service Integration (`moond startup`)**: Generates `systemd` and XML-escaped `launchd` boot startup templates with resolved absolute paths.
- [x] **Distribution, Docs & Quality**: Published `wsafight/moond` on `mooncakes.io`, built a bilingual Astro docs site (3-column TOC + interactive terminal demos), and backed everything with 36 unit tests and 27 E2E tests.

**Planned**

- [ ] **Prebuilt Binaries & One-Line Install**: Ship prebuilt macOS (`arm64` / `x86_64`) and Linux (`x86_64` / `arm64`) binaries via GitHub Releases, a `curl | sh` installer, Homebrew formula, and `moond self-update`.
- [ ] **Interactive `moond monit` TUI**: Extend the live dashboard with keyboard navigation, inline log tailing, and one-key `restart` / `reload` / `scale` actions.
- [ ] **MoonBit Ecosystem Tooling**: Add `moond init` with a published JSON Schema for `moond.json` IDE autocomplete, plus a lightweight MoonBit helper package for `MOOND_INSTANCE_ID` / `PORT`, `SO_REUSEPORT`, and health endpoints.
- [ ] **Full Windows Parity & CI Matrix**: Pair existing Windows metrics with Job Object process-tree cleanup, background daemonization, and Windows E2E CI coverage.

## Platform Behavior Differences

- **Linux (`SO_REUSEPORT`)**: Multiple workers can bind the exact same port via `TcpServer(..., reuse_port_lb=true)` and let the Linux kernel distribute incoming connections across CPU cores.
- **Cross-Platform Built-in TCP Reverse Proxy**: On macOS (or for services that do not enable `SO_REUSEPORT`), pass `--proxy-port <port>` (and optional `--proxy-base-port <port>`). `moond` automatically injects sequential `PORT` and `MOOND_WORKER_PORT` values into each worker and load-balances incoming TCP connections in round-robin order with automatic failover.

## Risks & Considerations

- **Standard Library Evolution**: `moonbitlang/core/async` is actively evolving; future MoonBit releases may introduce minor API adjustments.
- **Minimal C FFI Surface**: Keeping all platform-specific syscalls isolated inside `src/sys` ensures the core supervisor remains pure MoonBit and easy to maintain across platforms.
