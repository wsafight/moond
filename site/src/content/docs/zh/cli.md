---
title: CLI 与配置参考
description: moond 全部子命令、启动参数、环境变量以及 moond.json 声明式配置说明。
order: 2
section: 使用指南
---

## 子命令一览

| 命令 | 说明 |
| --- | --- |
| `moond start [options] <cmd> [args...]` | 启动并托管单实例或多实例应用 |
| `moond start <config.json>` | 从声明式 JSON 配置文件批量启动应用 |
| `moond ls [--json]` / `list` / `status` | 查看所有应用与实例的 PID、状态、内存（RSS）、CPU、重启次数与运行时长；`--json` 输出原始 JSON |
| `moond describe <name>` / `info` | 查看单个应用的完整配置、环境变量、日志路径与各实例指标 |
| `moond logs <name> [-n <lines>] [--err] [-f]` | 查看或按字节偏移增量追踪应用日志 |
| `moond flush [name]` | 清空指定应用（或全部应用）的日志文件 |
| `moond restart <name>` | 重启指定应用的全部实例 |
| `moond reload <name> [--wait-ms <ms>]` | 逐实例零停机滚动重启（每个实例启动后等待 `wait-ms`，默认 500ms） |
| `moond scale <name> <instances>` | 动态扩缩容实例数（扩容追加新实例，缩容优雅停止多余实例） |
| `moond stop <name>` | 优雅停止指定应用（`SIGTERM` + 进程组清理） |
| `moond delete <name>` / `rm` | 停止并从托管列表中移除应用 |
| `moond save` | 将当前应用配置持久化到 `MOOND_HOME/state.json` |
| `moond resurrect` | 自动拉起 daemon 并恢复 `state.json` 中的全部应用 |
| `moond startup [systemd\|launchd]` | 生成 Linux `systemd` 或 macOS `launchd` 开机自启配置模板 |
| `moond kill` | 优雅停止全部托管应用并关闭守护进程 |
| `moond version` | 查看当前版本号 |

## `start` 选项

| 选项 | 默认值 | 说明 |
| --- | --- | --- |
| `--name`, `-n <name>` | 命令文件名 | 指定应用名称 |
| `-i`, `--instances <n>` | `1` | 启动的 worker 实例数量 |
| `-e`, `--env KEY=VAL` | 无 | 为应用注入自定义环境变量（可重复传入） |
| `--cwd <dir>` | 当前目录 | 子进程工作目录 |
| `--max-restarts <n>` | `15` | 连续崩溃最大重启次数，超过后标记为 `errored` |
| `--restart-delay <ms>` | `1000` | 崩溃重启基础退避时间（指数退避，上限 30s） |
| `--min-uptime <ms>` | `10000` | 连续稳定运行超过该时长后，自动清零连续崩溃计数 |
| `--max-log-bytes <bytes>` | `10485760` (10MB) | 启动/重启及运行中定期检查，达到阈值自动轮转为 `.1` 并截断 |

## 自动注入的 Worker 环境变量

`moond` 会自动为每个被托管的 worker 注入以下变量，便于多实例服务区分自身身份：

- `MOOND_APP_NAME`：应用名称
- `MOOND_INSTANCE_ID`：当前实例编号（从 `0` 开始）
- `MOOND_INSTANCES`：该应用总实例数

## 声明式配置文件（`moond.json`）

当 `moond start` 的唯一参数以 `.json` 结尾时，会作为配置文件批量加载：

```json
{
  "apps": [
    {
      "name": "api",
      "cmd": "./my-moonbit-api",
      "args": ["--port", "8080"],
      "cwd": ".",
      "env": {
        "APP_ENV": "production"
      },
      "instances": 4,
      "max_restarts": 15,
      "restart_delay_ms": 1000,
      "min_uptime_ms": 10000,
      "max_log_bytes": 10485760
    },
    {
      "name": "worker",
      "cmd": "./my-moonbit-worker",
      "instances": 2
    }
  ]
}
```

## 全局环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `MOOND_HOME` | `~/.moond` | 数据目录，存放 `token`、`state.json`、`daemon.pid`、`daemon.lock` 与 `logs/` |
| `MOOND_PORT` | `19876` | Daemon 本机 HTTP 控制面监听端口（绑定 `127.0.0.1`） |
