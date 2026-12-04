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
# moond 0.1.0
```

## 启动第一个多实例服务

执行 `moond start` 时，若后台守护进程尚未运行，CLI 会自动通过 `spawn_orphan` 拉起脱离终端的 `moond daemon` 并初始化随机鉴权令牌：

```bash
moond start --name demo -i 2 -e GREETING=moonbit -- \
  /bin/sh -c 'echo "app=$MOOND_APP_NAME id=$MOOND_INSTANCE_ID/$MOOND_INSTANCES greeting=$GREETING"; sleep 60'
```

## 查看状态与追踪日志

```bash
# 查看所有托管应用与实例
moond ls

# 查看最近 20 行日志
moond logs demo -n 20

# 实时追踪日志输出（Ctrl+C 退出）
moond logs demo -f

# 查看 stderr 日志
moond logs demo --err
```

## 持久化与恢复

将当前正在托管的应用清单保存到 `state.json`，即便停止整个守护进程也可以一键拉起恢复：

```bash
moond save
moond kill
moond resurrect
```
