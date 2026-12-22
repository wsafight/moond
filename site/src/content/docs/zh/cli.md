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
| `moond start <config.json> [--only <name>] [--env <profile>]` | 从声明式 JSON 配置文件批量启动应用 |
| `moond apply <config.json> [--only <name>] [--env <profile>] [--wait <ms>]` | 幂等发版：缺失的启动、已运行的同步新 `env`/`args`/`instances` 并滚动重载（别名：`startOrReload`） |
| `moond ls [--json]` / `list` / `status` | 查看所有应用与实例的 PID、状态、实时 CPU%、内存（RSS）、重启次数与运行时长；`--json` 输出原始 JSON |
| `moond monit [--once]` / `top` | 交互式 ANSI 终端监控面板（`j/k` 选实例、`l` 内联日志、`r`/`R`/`+`/`-` 快捷操作） |
| `moond metrics` | 导出 Prometheus 文本格式指标（`/metrics`） |
| `moond init [path] [--force]` | 生成带 JSON Schema 补全的 `moond.json` 模板 |
| `moond self-update` | 从 GitHub Releases 自动下载并更新当前二进制 |
| `moond describe <name>` / `info` | 查看单个应用的完整配置、环境变量、监听/探针/内存策略、日志路径与各实例指标 |
| `moond logs <name\|name:id\|all> [-n <lines>] [--err] [-f] [--grep <kw>] [--since <ts>]` | 查看或增量追踪应用/单实例/全量彩色聚合日志，支持关键字与时间前缀过滤 |
| `moond flush [name\|all]` | 清空指定应用（或全部应用）的日志文件 |
| `moond restart <name\|name:id\|all\|config.json> [--only <name>]` | 重启指定应用、单个实例、全部应用或配置文件 |
| `moond reload <name\|name:id\|all\|config.json> [--only <name>] [--wait <ms>]` | 逐实例零停机滚动重启（配置探针时自动等待就绪） |
| `moond scale <name> <instances>` | 动态扩缩容实例数（扩容追加新实例，缩容优雅停止多余实例） |
| `moond stop <name\|name:id\|all\|config.json> [--only <name>]` | 优雅停止指定应用、单个实例、全部应用或配置文件 |
| `moond delete <name\|all\|config.json> [--only <name>]` / `rm` | 停止并从托管列表中移除应用 |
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
| `--max-log-bytes <bytes>` | `10485760` (10MB) | 启动/重启及运行中定期检查，达到阈值自动轮转并截断 |
| `--log-retain <n>` | `3` | 轮转保留的历史日志份数（`.1`..`.N`） |
| `--merge-logs` | `false` | 多实例合并写入 `<name>.out.log` / `<name>.err.log` |
| `--time` | `false` | 为每行日志自动添加本地时间戳 `[YYYY-MM-DD HH:MM:SS]` |
| `--kill-timeout <ms>` | `3000` | 优雅关闭 `SIGTERM` 超时时间（超时后强杀） |
| `--max-memory-restart <size>` | 关闭 | RSS 内存超过阈值时自动重启该实例（如 `256M`、`1G`） |
| `--cron-restart <expr>` | 关闭 | 标准 5 字段 cron 表达式，定时触发滚动重启 |
| `--health-url <url>` | 关闭 | HTTP GET 健康检查 URL（`2xx`/`3xx` 视为健康） |
| `--health-tcp <host:port>` | 关闭 | TCP 连接健康检查地址 |
| `--health-interval <ms>` | `5000` | 健康检查间隔（毫秒） |
| `--health-retries <n>` | `3` | 连续失败达到该次数后自动滚动重启 |
| `--watch [path]` | 关闭 | 监听文件或目录变化并自动防抖滚动重启（可重复传入，默认监听 `cwd`） |
| `--ignore-watch <pattern>` | `.git`、`node_modules`、`.mooncakes` | 忽略匹配的监听路径（可重复传入） |
| `--watch-delay <ms>` | `500` | 检测到变更后的防抖等待时间（毫秒） |
| `--proxy-port <port>` | 关闭 | 启用内置 TCP 反向代理端口，自动轮询分发流量至各在线 worker |
| `--proxy-base-port <port>` | `proxy_port + 1` | 内置 TCP 反向代理分配给 worker 的起始监听端口 |
| `--proxy-max-conns <n>` | `0`（不限） | 内置 TCP 代理最大并发连接数保护 |
| `--proxy-idle-ms <ms>` | `60000` | 内置 TCP 代理连接空闲超时时间（毫秒） |
| `--drain-timeout <ms>` | `5000` | 滚动重载前等待内置代理存量连接排空的超时时间 |
| `--wait-ready` | 关闭 | 重载时等待 worker 主动调用 `POST /apps/ready` 上报就绪 |
| `--webhook-url <url>` | 关闭 | 崩溃达上限、内存超限或健康失活时发送 JSON POST 告警 |
| `--alert-cmd <cmd>` | 关闭 | 崩溃达上限、内存超限或健康失活时执行的本机告警脚本 |
| `--log-compress` | 关闭 | 轮转历史日志后在后台异步 `gzip` 压缩为 `.gz` |
| `--only <name>` | 全部应用 | 对 `moond.json` 执行命令时仅操作指定应用 |

## 自动注入的 Worker 环境变量

`moond` 会自动为每个被托管的 worker 注入以下变量，便于多实例服务区分自身身份：

- `MOOND_APP_NAME`：应用名称
- `MOOND_INSTANCE_ID`：当前实例编号（从 `0` 开始）
- `MOOND_INSTANCES`：进程启动时的应用总实例数（启动快照；`scale` 不会改写已运行进程中的值，新启动的进程会看到最新值）
- `MOOND_WORKER_PORT` / `PORT`：仅在启用 `--proxy-port`（或 `moond.json` 中配置 `proxy_port`）时注入，值为 `proxy_base_port + MOOND_INSTANCE_ID`

配置文件中的相对 `cwd` 以该配置文件所在目录为基准；命令行 `--cwd` 的相对路径以调用者当前目录为基准。两者都会在请求发送前转换为绝对路径。配置文件模式下，`--env <profile>` 选择 `env_<profile>` 配置段；`KEY=VALUE` 覆盖仅用于直接启动命令模式。只有 `.json` 路径后没有其他命令参数时才会被当作配置文件；可使用 `moond start -- ./worker.json` 强制按可执行命令启动。

滚动重载默认等待应用级 `health_url` / `health_tcp`。若需精确探测每个新实例，可在地址中使用 `{port}`（或 `{worker_port}`）、`{instance}` / `{id}` 占位符，例如 `http://127.0.0.1:{port}/health` 或 `127.0.0.1:{port}`；`{port}` 会替换为该实例的 `MOOND_WORKER_PORT`。也可以使用 `--wait-ready` 等待 worker 主动上报。就绪超时会使 reload/apply 返回失败并停止后续滚动步骤。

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
        "APP_ENV": "development"
      },
      "env_production": {
        "APP_ENV": "production"
      },
      "instances": 4,
      "proxy_port": 8080,
      "proxy_base_port": 18080,
      "health_url": "http://127.0.0.1:8080/health",
      "max_memory_restart": "512M",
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

`moond save` 会同时保存每个实例的期望运行状态；之后的 `moond resurrect` 只启动之前处于运行/重启中的实例，主动停止或已进入 `errored` 的实例保持停止。旧版没有实例状态的 `state.json` 仍可读取，并按全部启动处理。`MOOND_HOME` 和日志目录会收紧为仅当前用户可访问，`state.json`、`token` 与 PID 文件使用 `0600` 权限；状态文件中的环境变量仍可能包含秘密，请不要将其提交到版本库。
