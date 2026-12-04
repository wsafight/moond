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
- **macOS (Local Development)**: `SO_REUSEPORT` does not perform Linux-style multi-process load balancing. In development, workers can offset ports by `MOOND_INSTANCE_ID` (as shown in `examples/http-cluster`).

## Risks & Considerations

- **Standard Library Evolution**: `moonbitlang/core/async` is actively evolving; future MoonBit releases may introduce minor API adjustments.
- **Minimal C FFI Surface**: Keeping all platform-specific syscalls isolated inside `src/sys` ensures the core supervisor remains pure MoonBit and easy to maintain across platforms.
