---
title: 项目定位与演进
description: moond 的产品定位、平台行为差异、风险提示与后续演进方向。
order: 4
section: 设计与原理
---

## 为什么做 `moond`

**作为 MoonBit 生态里的专属进程管理工具是合理的，作为通用的 PM2 替代品不合理。**

- **合理之处**：MoonBit 目前在进程内无法直接利用多核，生态中也没有内置或现成的进程管理工具。`moond` 负责拉起多个服务实例、崩溃退避重启、日志落盘与多进程端口分发，补齐相当于 Node.js `cluster + PM2` 的缺口，且编译为单个原生二进制、无外部运行时依赖。
- **不做通用替代品**：进程管理器本身几乎没有计算密集型开销，通用进程托管已经由 `systemd`、`supervisord` 和容器编排平台解决；`moond` 的价值在于轻量、贴合 MoonBit 服务部署场景，而不是全面对标 PM2。

## 演进路线图

围绕「轻量、零依赖、深度贴合 MoonBit 服务部署」的产品边界，按 **功能演进、性能优化、体验与生态** 三个维度梳理当前已落地能力与后续规划：

### 功能演进

**已完成**

- [x] **单二进制守护与安全控制面**：首次 `start` 自动脱离终端拉起 daemon、锁文件防重、先绑端口后写凭证、`0600` 权限 Bearer Token（常数时间校验）与 App 名称安全校验。
- [x] **多实例自愈与守卫**：支持 `-i <n>`、稳定时长清零（`--min-uptime`）、指数退避重启、内存守卫（`--max-memory-restart`）、5 字段 `--cron-restart` 与带 3s 超时的 HTTP/TCP 健康探针（`--health-url` / `--health-tcp`）。
- [x] **零停机运维与声明式配置**：`moond reload` 滚动重载、`moond scale` 动态扩缩容、`moond apply --env` 幂等热更新、单实例/全量控制（`name:id` / `all`）与 `moond.json` 全生命周期操作。
- [x] **内置四层 TCP 反向代理（`--proxy-port`）**：自动为每个 worker 注入 `PORT` / `MOOND_WORKER_PORT`，支持健康优先轮询分发与连接失败自动故障切换。
- [x] **持久化与日志系统**：原子写入 `state.json`（`save` / `resurrect`）、按字节偏移增量追踪（`logs <name:id> -f`）、`--time` 行级时间戳与 `--merge-logs` 合并日志。

- [x] **无损连接排空与主动就绪通知（Graceful Drain & Ready Signal）**：内置代理在 `reload` 期间先排空旧 worker 存量连接（`--drain-timeout`），并支持 worker 主动 `POST /apps/ready` 上报就绪（`--wait-ready`）。
- [x] **Unix Domain Socket 控制面**：除 `127.0.0.1:19876` 外自动提供 `0600` 权限的 `~/.moond/moond.sock` 通道。
- [x] **可观测性与告警钩子**：暴露 Prometheus 兼容的 `/metrics` 端点（`moond metrics`），并支持崩溃循环/内存超限/健康失活时触发 `--webhook-url` 或 `--alert-cmd`。
- [x] **日志检索与多应用聚合**：支持 `moond logs all -f` 多应用彩色前缀聚合追踪，以及 `--grep`、`--since` 过滤。

### 性能优化

**已完成**

- [x] **原子本地时间与按秒缓存**：C FFI 单次 `localtime_r` 打包返回完整本地时间，消除跨秒撕裂；`--time` 日志时间戳按秒缓存，降低高频输出开销。
- [x] **进程指标采集缓存**：macOS `proc_pidinfo` 增加 50ms 单槽缓存，避免同一轮采样 RSS 与 CPU 触发重复系统调用。
- [x] **低内存流式日志 I/O**：日志管道常驻 fd、流式分块 `copytruncate` 多份轮转与 `logs -n` 尾部窗口读取，避免大日志文件整块载入内存。
- [x] **并发调度与快速变更检测**：并发批量停机、应用级细粒度 `Semaphore` 并发锁、Cron/Watch 异步非阻塞触发，以及 64 位 FNV-1a 目录变更哈希。

- [x] **OS 原生文件事件监听（`kqueue` / `inotify`）**：在 macOS / Linux 下优先通过内核事件监听变更，空闲时跳过全量目录遍历。
- [x] **内置 TCP 代理连接治理**：支持活跃连接数统计、`--proxy-max-conns` 最大连接保护与 `--proxy-idle-ms` 空闲连接超时回收。
- [x] **大规模实例分层采样与日志压缩**：在线实例超过 16 个时自动分片采样降低系统调用毛刺，支持 `--log-compress` 历史轮转日志后台异步 `.gz` 压缩。

### 体验与生态

**已完成**

- [x] **跨平台实时监控体验**：`moond ls` / `ls --json`、`moond describe`、`moond monit` 实时展示 CPU%、RSS 与健康状态（支持 macOS / Linux / Windows 指标采集）。
- [x] **系统服务集成（`moond startup`）**：一键生成规范化绝对路径的 `systemd` 与 `launchd`（含 plist XML 转义）开机自启配置。
- [x] **包分发、文档与质量保障**：已发布 `wsafight/moond` 至 `mooncakes.io`，配套中英文文档站（三栏 TOC + 交互式终端演示）以及 36 个单元测试 + 27 项端到端回归测试。

- [x] **预编译二进制与一键安装**：GitHub Releases 多架构发布矩阵（macOS/Linux x86_64 & arm64）、`scripts/install.sh` 一键安装脚本、`Formula/moond.rb` 与 `moond self-update`。
- [x] **交互式 `moond monit` TUI**：支持键盘 `j/k`/方向键选择实例、`l` 内联查看实时日志、`r`/`R`/`+`/`-` 快捷运维与 `q` 优雅退出。
- [x] **MoonBit 生态脚手架与辅助库**：提供 `moond init`、`schema/moond.schema.json`（IDE 自动补全）及 `wsafight/moond/sdk` 辅助包（`worker_port` / `reuse_port_enabled` / `notify_ready`）。
- [x] **Windows 进程树与 CI 矩阵**：补齐 Windows 进程树递归清理与 GitHub Actions `windows-latest` 测试构建矩阵。

## 平台行为差异

- **`SO_REUSEPORT` 负载均衡**：`moonbitlang/core/async/socket` 的 `reuse_port_lb=true` **仅在 Linux 生效**（macOS / BSD / Windows 上会被忽略），且要求 worker 自身开启该选项。
- **跨平台内置 TCP 反向代理**：针对开发机（macOS）或未开启 `SO_REUSEPORT` 的普通服务，`moond` 内置了四层 TCP 反向代理（`--proxy-port` / `--proxy-base-port`）。开启后会自动为每个 worker 注入递增的 `PORT` 与 `MOOND_WORKER_PORT`，并在 daemon 内以轮询 + 健康感知 + 连接失败自动切换的方式分发流量。

## 风险与注意事项

- **标准库演进风险**：`moonbitlang/core/async` 仍在持续演进（例如自定义信号处理仍在官方规划中），后续随 MoonBit 版本升级可能需要小幅适配 API。
- **C FFI 边界控制**：所有平台相关的 C 代码均收敛在 `src/sys/` 内，核心调度逻辑保持纯 MoonBit 实现，以降低维护与跨平台构建成本。
