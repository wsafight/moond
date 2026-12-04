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

## Platform Behavior Differences

- **Linux (`SO_REUSEPORT`)**: Multiple workers can bind the exact same port via `TcpServer(..., reuse_port_lb=true)` and let the Linux kernel distribute incoming connections across CPU cores.
- **Cross-Platform Built-in TCP Reverse Proxy**: On macOS (or for services that do not enable `SO_REUSEPORT`), pass `--proxy-port <port>` (and optional `--proxy-base-port <port>`). `moond` automatically injects sequential `PORT` and `MOOND_WORKER_PORT` values into each worker and load-balances incoming TCP connections in round-robin order with automatic failover.

## Risks & Considerations

- **Standard Library Evolution**: `moonbitlang/core/async` is actively evolving; future MoonBit releases may introduce minor API adjustments.
- **Minimal C FFI Surface**: Keeping all platform-specific syscalls isolated inside `src/sys` ensures the core supervisor remains pure MoonBit and easy to maintain across platforms.

## Roadmap & Milestones (P0 & P1 Completed)

All planned P1 capabilities on top of the P0 core have now shipped:

- [x] **Zero-Downtime Rolling Reload (`moond reload`)**: Restarts instances one by one and waits for readiness probes when configured.
- [x] **Live CPU & Memory Metrics**: Real-time per-worker CPU% and RSS memory across `moond ls`, `moond monit`, and `moond describe` (macOS / Linux / Windows).
- [x] **System Service Integration (`moond startup`)**: Generates ready-to-use `systemd` and `launchd` boot startup templates with resolved absolute paths.
- [x] **Built-in TCP Reverse Proxy (`--proxy-port`)**: Out-of-the-box round-robin multi-instance load balancing and failover for macOS or non-`SO_REUSEPORT` services.
