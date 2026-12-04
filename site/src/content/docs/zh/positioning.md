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

**未完成**

- [ ] **无损连接排空与主动就绪通知（Graceful Drain & Ready Signal）**：内置代理在 `reload` 期间先排空旧 worker 存量连接，并支持 worker 主动上报 `ready` 信号，实现真正的零丢包热切换。
- [ ] **Unix Domain Socket 控制面**：除 `127.0.0.1:19876` 外提供 `~/.moond/moond.sock` 通道，消除本机端口冲突并进一步收紧文件权限边界。
- [ ] **可观测性与告警钩子**：暴露 Prometheus 兼容的 `/metrics` 端点（实例状态、重启次数、RSS、CPU%、健康态），支持崩溃循环/内存超限/健康失活时触发 Webhook 或本地脚本告警。
- [ ] **日志检索与多应用聚合**：支持 `moond logs all -f` 多应用彩色前缀聚合追踪，以及按关键字、时间范围过滤历史日志。

### 性能优化

**已完成**

- [x] **原子本地时间与按秒缓存**：C FFI 单次 `localtime_r` 打包返回完整本地时间，消除跨秒撕裂；`--time` 日志时间戳按秒缓存，降低高频输出开销。
- [x] **进程指标采集缓存**：macOS `proc_pidinfo` 增加 50ms 单槽缓存，避免同一轮采样 RSS 与 CPU 触发重复系统调用。
- [x] **低内存流式日志 I/O**：日志管道常驻 fd、流式分块 `copytruncate` 多份轮转与 `logs -n` 尾部窗口读取，避免大日志文件整块载入内存。
- [x] **并发调度与快速变更检测**：并发批量停机、应用级细粒度 `Semaphore` 并发锁、Cron/Watch 异步非阻塞触发，以及 64 位 FNV-1a 目录变更哈希。

**未完成**

- [ ] **OS 原生文件事件监听（`kqueue` / `inotify` / `FSEvents`）**：替代当前 500ms 目录轮询，将大仓库下的空闲 CPU 与磁盘 I/O 降至接近零。
- [ ] **内置 TCP 代理连接治理与缓冲复用**：补充活跃连接数统计、最大连接数保护、空闲连接超时回收与更低分配的双向转发缓冲。
- [ ] **大规模实例分层采样与日志压缩**：实例数较多时采用分层/按需指标快照降低控制面抖动，历史轮转日志支持后台异步 `.gz` 压缩。

### 体验与生态

**已完成**

- [x] **跨平台实时监控体验**：`moond ls` / `ls --json`、`moond describe`、`moond monit` 实时展示 CPU%、RSS 与健康状态（支持 macOS / Linux / Windows 指标采集）。
- [x] **系统服务集成（`moond startup`）**：一键生成规范化绝对路径的 `systemd` 与 `launchd`（含 plist XML 转义）开机自启配置。
- [x] **包分发、文档与质量保障**：已发布 `wsafight/moond` 至 `mooncakes.io`，配套中英文文档站（三栏 TOC + 交互式终端演示）以及 36 个单元测试 + 27 项端到端回归测试。

**未完成**

- [ ] **预编译二进制与一键安装**：通过 GitHub Releases 分发 macOS (`arm64` / `x86_64`) 与 Linux (`x86_64` / `arm64`) 单文件二进制，提供 `curl | sh` 安装脚本、Homebrew formula 与 `moond self-update`。
- [ ] **交互式 `moond monit` TUI**：在当前实时面板基础上支持键盘上下选择实例、内联实时日志与快捷键触发 `restart` / `reload` / `scale`。
- [ ] **MoonBit 生态脚手架与辅助库**：提供 `moond init` 与 `moond.json` JSON Schema（IDE 自动补全），以及轻量 MoonBit 辅助库封装 `MOOND_INSTANCE_ID` / `PORT`、`SO_REUSEPORT` 与健康探针路由。
- [ ] **Windows 完整支持与 CI 矩阵**：在现有指标采集基础上补齐 Windows Job Object 进程树清理、后台守护化与自动化端到端测试。

## 平台行为差异

- **`SO_REUSEPORT` 负载均衡**：`moonbitlang/core/async/socket` 的 `reuse_port_lb=true` **仅在 Linux 生效**（macOS / BSD / Windows 上会被忽略），且要求 worker 自身开启该选项。
- **跨平台内置 TCP 反向代理**：针对开发机（macOS）或未开启 `SO_REUSEPORT` 的普通服务，`moond` 内置了四层 TCP 反向代理（`--proxy-port` / `--proxy-base-port`）。开启后会自动为每个 worker 注入递增的 `PORT` 与 `MOOND_WORKER_PORT`，并在 daemon 内以轮询 + 健康感知 + 连接失败自动切换的方式分发流量。

## 风险与注意事项

- **标准库演进风险**：`moonbitlang/core/async` 仍在持续演进（例如自定义信号处理仍在官方规划中），后续随 MoonBit 版本升级可能需要小幅适配 API。
- **C FFI 边界控制**：所有平台相关的 C 代码均收敛在 `src/sys/` 内，核心调度逻辑保持纯 MoonBit 实现，以降低维护与跨平台构建成本。
