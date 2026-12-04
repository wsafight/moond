---
title: 快速开始
description: 编译 moond 原生二进制并启动第一个多实例托管服务。
order: 1
section: 使用指南
---

## 环境要求

- **MoonBit 工具链**：需包含标准库 `moonbitlang/core/async`（已验证 `moon 0.1.20261126`）。
- **C 工具链**：用于编译 Native 后端及 `src/sys` 的薄 C FFI 适配层（macOS / Linux）。

## 编译二进制

在项目根目录执行：

```bash
moon build --target native
```

编译产物位于 `_build/native/debug/build/main/main.exe`。你可以将其软链或复制到 `PATH` 下命名为 `moond`：

```bash
ln -sf "$(pwd)/_build/native/debug/build/main/main.exe" /usr/local/bin/moond
moond version
# moond 0.2.0
```

## 启动第一个多实例服务

执行 `moond start` 时，若后台守护进程尚未运行，CLI 会自动通过 `spawn_orphan` 拉起脱离终端的 `moond daemon` 并初始化随机鉴权令牌：

```bash
moond start --name demo -i 2 -e GREETING=moonbit -- \
  /bin/sh -c 'echo "app=$MOOND_APP_NAME id=$MOOND_INSTANCE_ID/$MOOND_INSTANCES greeting=$GREETING"; sleep 60'
```

## 查看状态、监控与追踪日志

```bash
# 查看所有托管应用与实例（支持 JSON 输出）
moond ls
moond ls --json
moond describe demo

# 打开实时 ANSI 监控面板
moond monit

# 查看最近 20 行日志 / 实时追踪 / 仅看单个实例或 stderr
moond logs demo -n 20
moond logs demo -f
moond logs demo:0 -f
moond logs demo --err
```

## 动态扩缩容与零停机滚动重载

```bash
# 动态扩容至 4 个实例
moond scale demo 4

# 零停机逐实例滚动重启
moond reload demo --wait 500
```

## 内置 TCP 反向代理（跨平台多实例负载均衡）

在 macOS 或未开启 `SO_REUSEPORT` 的服务上，可直接通过 `--proxy-port` 开启内置四层 TCP 反代。`moond` 会自动为每个 worker 注入递增的 `PORT` / `MOOND_WORKER_PORT` 并将外部流量轮询分发给健康的在线实例：

```bash
moond start --name web -i 2 --proxy-port 8080 -- ./my-http-server
moond describe web
```

## 持久化与开机自启

将当前正在托管的应用清单保存到 `state.json`，即便停止整个守护进程也可以一键拉起恢复：

```bash
moond save
moond kill
moond resurrect
```

生成 Linux `systemd` 或 macOS `launchd` 开机自启配置模板：

```bash
moond startup systemd
moond startup launchd
```
