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

## 平台行为差异

- **`SO_REUSEPORT` 负载均衡**：`moonbitlang/core/async/socket` 的 `reuse_port_lb=true` **仅在 Linux 生效**（macOS / BSD / Windows 上会被忽略），且要求 worker 自身开启该选项。
- **跨平台内置 TCP 反向代理**：针对开发机（macOS）或未开启 `SO_REUSEPORT` 的普通服务，`moond` 内置了四层 TCP 反向代理（`--proxy-port` / `--proxy-base-port`）。开启后会自动为每个 worker 注入递增的 `PORT` 与 `MOOND_WORKER_PORT`，并在 daemon 内以轮询 + 健康感知 + 连接失败自动切换的方式分发流量。

## 风险与注意事项

- **标准库演进风险**：`moonbitlang/core/async` 仍在持续演进（例如自定义信号处理仍在官方规划中），后续随 MoonBit 版本升级可能需要小幅适配 API。
- **C FFI 边界控制**：所有平台相关的 C 代码均收敛在 `src/sys/` 内，核心调度逻辑保持纯 MoonBit 实现，以降低维护与跨平台构建成本。

## 路线图与里程碑（P0 & P1 已全部完成）

在 P0 核心能力（Token 鉴权、稳定时长 + 指数退避重启、环境变量与实例 ID 注入、`moond.json`、状态持久化、`logs -f` 与日志轮转）之上，原定 P1 路线图已全部落地：

- [x] **零停机滚动重启（`moond reload`）**：多实例逐个平滑重启，配置健康探针时自动等待就绪。
- [x] **进程 CPU / 内存指标采集**：在 `moond ls`、`moond monit`、`moond describe` 中实时展示每个 worker 的 CPU% 与 RSS 内存（支持 macOS / Linux / Windows）。
- [x] **系统服务集成（`moond startup`）**：一键生成规范化绝对路径的 `systemd` / `launchd` 开机自启配置。
- [x] **内置 TCP 反向代理（`--proxy-port`）**：为 macOS 或未开启 `SO_REUSEPORT` 的服务提供开箱即用的多实例轮询负载均衡与故障切换。
