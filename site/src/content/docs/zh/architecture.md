---
title: 架构与技术实现
description: 基于 MoonBit 标准库 core/async 的单二进制架构、监督策略与 C FFI 边界。
order: 3
section: 设计与原理
---

## 单二进制架构

`moond` 编译为单个 Native 可执行文件，同时承担 **CLI 客户端** 与 **后台守护进程（`moond daemon`）** 两种角色：

```text
moond start / ls / logs / reload / scale / apply / save ...
          │
          │  HTTP (127.0.0.1:19876) + Bearer Token (constant-time)
          ▼
    moond daemon (setsid 脱离终端)
      ├── TaskGroup 监督循环 & 应用级并发锁 (worker 0, 1, ...)
      ├── 内置 L4 TCP 反向代理 (--proxy-port 轮询与故障切换)
      ├── 健康探针 (3s 超时)、内存守卫、Cron 与文件监听
      ├── 日志落盘 & 流式多份轮转 (MOOND_HOME/logs/)
      └── 原子状态持久化 (MOOND_HOME/state.json)
```

- **自动拉起与启动顺序安全**：CLI 执行 `start` / `resurrect` 时先探测 `/health`；若 daemon 未运行，通过 `MOOND_HOME/daemon.lock` 防止并发重复拉起，并调用 `spawn_orphan` 启动 `moond daemon --detach`。Daemon **先成功绑定控制面监听端口，再写入 `token` 与 `daemon.pid`**，避免误拉起破坏运行中实例的鉴权凭证。
- **控制面鉴权与输入校验**：Daemon 生成 `0600` 权限的随机 `MOOND_HOME/token`，除 `/health` 外所有接口均采用常数时间比较校验 `Authorization: Bearer <token>`；应用名强制限制为 `[A-Za-z0-9._-]`，防止日志路径穿越或选择器歧义。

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
3. **跨平台进程指标与原子时间（`process_rss_bytes()` / `process_cpu_ms()` / `local_time()`）**：
   - macOS 使用 `proc_pidinfo(PROC_PIDTASKINFO)` 并带 50ms 单槽采样缓存，避免单轮同时采样 RSS 与 CPU 触发重复系统调用；Linux 读取 `/proc/<pid>/statm` 与 `/proc/<pid>/stat`；Windows 通过 `GetProcessMemoryInfo` / `GetProcessTimes` 采集。
   - 本地时间通过单次 `time()` + `localtime_r` 打包返回完整结构体，彻底消除跨秒/跨分钟的时间撕裂。
4. **未来扩展边界**：
   - 自定义信号回调（如收到 `SIGHUP` 热重载而不退出）需借助 `sigaction()`。

## 崩溃重启与日志轮转策略

- **稳定时长清零（`min_uptime_ms`）**：若 worker 连续稳定运行超过 `min_uptime_ms`（默认 10 秒）后才异常退出，则重置连续崩溃计数，避免长周期偶发崩溃累计触发永久停机。
- **指数退避**：短时间连续崩溃时，重启等待按 `restart_delay_ms * 2^(n-1)` 递增（上限 30 秒），超过 `max_restarts` 后状态置为 `errored`。
- **运行时日志轮转与增量追踪**：Daemon 后台任务每 5 秒检查所有托管实例日志大小，达到 `max_log_bytes` 时自动执行 copytruncate（备份至 `.1` 并原地截断，避免已打开写入 fd 失效）；`moond logs -f` 通过 `File::at(offset)` 按字节偏移增量读取，并自动感知截断/轮转。
