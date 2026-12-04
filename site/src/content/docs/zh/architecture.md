---
title: 架构与技术实现
description: 基于 MoonBit 标准库 core/async 的单二进制架构、监督策略与 C FFI 边界。
order: 3
section: 设计与原理
---

## 单二进制架构

`moond` 编译为单个 Native 可执行文件，同时承担 **CLI 客户端** 与 **后台守护进程（`moond daemon`）** 两种角色：

```text
moond start / ls / logs / save ...
          │
          │  HTTP (127.0.0.1:19876) + Bearer Token
          ▼
    moond daemon (setsid 脱离终端)
      ├── TaskGroup 监督循环 (worker 0, 1, ...)
      ├── 日志落盘 & 按大小轮转 (MOOND_HOME/logs/)
      └── 状态持久化 (MOOND_HOME/state.json)
```

- **自动拉起与防重**：CLI 执行 `start` / `resurrect` 时先探测 `/health`；若 daemon 未运行，通过 `MOOND_HOME/daemon.lock` 防止并发重复拉起，并调用 `spawn_orphan` 启动 `moond daemon --detach`。
- **控制面鉴权**：Daemon 启动时生成 `0600` 权限的随机 `MOOND_HOME/token`；除 `/health` 外，所有控制面接口均强制校验 `Authorization: Bearer <token>`。

## 基于 `moonbitlang/core/async` 的核心能力

官方异步库已逐步迁入标准库 **`moonbitlang/core/async`**（替代原独立包 `moonbitlang/async`），支持 Native 后端（Linux `epoll` / macOS `kqueue` / Windows `IOCP`）。`moond` 直接复用其中的原生能力：

- **子进程管理（`process`）**：通过 `Cmd::spawn`、`wait`、优雅取消（`graceful_cancel`）、文件重定向（`ProcessOutput::AppendFile`）以及 `spawn_orphan` 实现托管与守护进程脱离拉起。
- **多进程端口共享（`socket`）**：`TcpServer` / `UdpServer` 已支持 `reuse_port_lb=true`（底层 `SO_REUSEPORT`），在 Linux 下可由多个 MoonBit worker 直接绑定同一端口，由内核完成连接负载均衡，无需跨进程传递 socket fd。
- **优雅退出信号（`signal`）**：通过 `set_global_cancellation_signals` 监听 `SIGINT`、`SIGTERM`、`SIGHUP`、`SIGBREAK`，实现 daemon 与 `logs -f` 的优雅取消退出。
- **日志与本机控制面（`fs` / `http` / `socket`）**：提供异步文件读写与本机 HTTP 控制服务器。

## 薄 C FFI 边界（`src/sys`）

目前官方扩展库（`moonbitlang/x`）与社区（mooncakes.io）均无完整的 POSIX / sysinfo 封装，因此 `moond` 将极少量系统调用收敛在独立的 `src/sys/stub.c` 中：

1. **标准 Unix Daemonize（`setsid()`）**：`spawn_orphan` 不会自动创建新会话，通过 `setsid()` 彻底脱离控制终端。
2. **进程号与进程组清理（`getpid()` / `kill()` / `kill_group()`）**：用于记录 `daemon.pid`、检测锁文件进程是否存活，以及在停止 worker 时清理整个进程组（防止 shell 启动的孙进程残留）。
3. **跨平台进程指标采集（`process_rss_bytes()` / `process_cpu_ms()`）**：在 macOS 上通过 `proc_pidinfo(PROC_PIDTASKINFO)`，在 Linux 上读取 `/proc/<pid>/statm` 与 `/proc/<pid>/stat` 获取实时 RSS 内存与累计 CPU 耗时。
4. **未来扩展边界**：
   - 自定义信号回调（如收到 `SIGHUP` 热重载而不退出）需借助 `sigaction()`。
   - 非 Linux 平台的 Cluster 单端口分发可采用 `moond` 内置反向代理，或借助 `TcpServer::fd()` + Unix Domain Socket `SCM_RIGHTS` 传递 fd。

## 崩溃重启与日志轮转策略

- **稳定时长清零（`min_uptime_ms`）**：若 worker 连续稳定运行超过 `min_uptime_ms`（默认 10 秒）后才异常退出，则重置连续崩溃计数，避免长周期偶发崩溃累计触发永久停机。
- **指数退避**：短时间连续崩溃时，重启等待按 `restart_delay_ms * 2^(n-1)` 递增（上限 30 秒），超过 `max_restarts` 后状态置为 `errored`。
- **运行时日志轮转与增量追踪**：Daemon 后台任务每 5 秒检查所有托管实例日志大小，达到 `max_log_bytes` 时自动执行 copytruncate（备份至 `.1` 并原地截断，避免已打开写入 fd 失效）；`moond logs -f` 通过 `File::at(offset)` 按字节偏移增量读取，并自动感知截断/轮转。
