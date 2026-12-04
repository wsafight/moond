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
- **跨平台回退方案**：开发机（macOS）与生产环境（Linux）存在差异。对于不支持 `SO_REUSEPORT` 或无法修改监听代码的普通服务，可通过反代转发或环境变量端口偏移（基于 `MOOND_INSTANCE_ID`）配合上游负载均衡使用。

## 风险与注意事项

- **标准库演进风险**：`moonbitlang/core/async` 仍在持续演进（例如自定义信号处理仍在官方规划中），后续随 MoonBit 版本升级可能需要小幅适配 API。
- **C FFI 边界控制**：所有平台相关的 C 代码均收敛在 `src/sys/` 内，核心调度逻辑保持纯 MoonBit 实现，以降低维护与跨平台构建成本。

## 后续路线图（P1）

在当前已完成的全部 P0 核心能力（Token 鉴权、稳定时长 + 指数退避重启、环境变量与实例 ID 注入、`moond.json`、状态持久化、`logs -f` 与日志轮转）之上，后续按需推进：

1. **零停机滚动重启（`moond reload`）**：多实例逐个平滑重启，避免服务中断。
2. **进程 CPU / 内存指标采集**：在 `moond ls` 中实时展示每个 worker 的资源占用。
3. **系统服务集成**：一键生成 `systemd` / `launchd` 开机自启配置。
4. **内置 TCP 反代**：为 macOS 或未开启 `SO_REUSEPORT` 的服务提供开箱即用的多实例流量分发。
