# moond

[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-wsafight%2Fmoond-818cf8?style=flat-square)](https://mooncakes.io/docs/wsafight/moond)
[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-38bdf8?style=flat-square)](https://wsafight.github.io/moond/zh/)
[![License](https://img.shields.io/badge/license-MIT-34d399?style=flat-square)](https://github.com/wsafight/moond/blob/main/LICENSE)

[English](https://github.com/wsafight/moond/blob/main/README.md) | **简体中文**

面向 [MoonBit](https://www.moonbitlang.com/) 生态的轻量级原生进程管理器（Daemon & Cluster Supervisor）。

基于最新 MoonBit 标准库 `moonbitlang/core/async` 与 Native 后端构建，编译为**单个无外部运行时依赖的原生二进制**，负责拉起多个服务实例、崩溃退避重启、日志落盘轮转、本机 Token 鉴权控制面以及状态持久化恢复。

## 核心特性

- **单二进制架构**：同一个二进制同时承担 CLI 客户端与后台守护进程（`moond daemon`），执行 `moond start` 时自动脱离终端拉起后台守护进程。
- **多实例托管、滚动重启、动态扩缩容与内置 TCP 反代**：支持 `-i <n>`、`moond reload <name>` 逐实例零停机滚动重启、`moond scale <name> <n>` 动态扩缩容、可选 `--proxy-port <port>` 启用内置四层轮询负载均衡（自动注入 `PORT` / `MOOND_WORKER_PORT`），并自动注入 `MOOND_APP_NAME`、`MOOND_INSTANCE_ID`、`MOOND_INSTANCES`。
- **生产级自愈与守卫**：支持 `--min-uptime`、`--restart-delay`、`--max-restarts`、`--kill-timeout`、`--max-memory-restart`（如 `512M` 内存超限自动重启）、HTTP/TCP 健康探针（`--health-url` / `--health-tcp`，滚动重启就绪等待 + 异常自动自愈）以及 5 字段 `--cron-restart` 定时重启。
- **实时监控面板与运维输出**：`moond ls` 与 `moond monit` 实时展示每个实例的 CPU%、RSS 内存与健康状态，支持 `ls --json`、`describe <name>`、`all` / `<name>:<id>` 快捷操作与 `startup [systemd|launchd]`。
- **声明式配置热更新与状态持久化**：支持对 `moond.json` 直接执行 `start` / `apply`（`startOrReload`，自动同步变更的 `env`/`args`/`instances` 并滚动生效）/ `reload` / `restart` / `stop` / `delete`，支持 `--only` 与 `--env`。
- **日志增强与自动轮转**：支持增量 `logs -f`、`flush [name|all]`、`--log-retain <n>` 多份归档、`--merge-logs` 合并日志与 `--time` 行级时间戳。

## 快速开始

### 环境要求

- MoonBit 最新工具链（需包含 `moonbitlang/core/async`，本机已验证 `moon 0.1.20261126`）
- Native 后端 C 编译器（macOS / Linux）

### 安装与构建

```bash
# 安装预编译二进制（macOS arm64 / Linux x86_64+arm64）
curl -fsSL https://raw.githubusercontent.com/wsafight/moond/main/scripts/install.sh | sh

# Windows：从 Releases 页面下载 moond-windows-x86_64.zip
# https://github.com/wsafight/moond/releases

# 从 mooncakes.io 引入模块
moon add wsafight/moond

# 或从源码编译独立 Native 二进制
moon build --target native
# 产物位置：_build/native/debug/build/main/main.exe
```

> 平台说明：预编译 Linux 二进制动态链接 glibc（Ubuntu 24.04），较老的发行版请从源码构建；MoonBit 工具链不支持 macOS x86_64，因此没有 Intel Mac 预编译包，需从源码构建。

### 基本用法

```bash
BIN=./_build/native/debug/build/main/main.exe

# 启动 2 个实例并传入环境变量（会自动拉起后台 daemon）
$BIN start --name demo -i 2 -e PORT=8080 -- /bin/sh -c 'echo "worker $MOOND_INSTANCE_ID/$MOOND_INSTANCES"; sleep 60'

# 查看所有托管进程（支持 --json）、实时监控面板与单应用详情
$BIN ls
$BIN ls --json
$BIN monit
$BIN describe demo

# 零停机滚动重启 & 动态扩缩容
$BIN reload demo --wait-ms 500
$BIN scale demo 4

# 查看或增量实时追踪日志 / 清空日志
$BIN logs demo -n 20
$BIN logs demo -f
$BIN flush demo

# 重启 / 停止 / 删除应用
$BIN restart demo
$BIN stop demo
$BIN delete demo

# 持久化当前清单 & 重启后恢复 & 生成开机自启模板
$BIN save
$BIN kill
$BIN resurrect
$BIN startup systemd   # 或 launchd
```

### 声明式配置（`moond.json`）

```json
{
  "apps": [
    {
      "name": "api",
      "cmd": "./my-moonbit-api",
      "args": ["--port", "8080"],
      "cwd": ".",
      "env": { "APP_ENV": "prod" },
      "instances": 4,
      "max_restarts": 15,
      "restart_delay_ms": 1000,
      "min_uptime_ms": 10000,
      "max_log_bytes": 10485760
    }
  ]
}
```

```bash
# 按配置启动（支持 --only 过滤单应用、--env 合并 env_production）
$BIN start moond.json --only api --env production

# 幂等发版：缺失的启动、已运行的滚动重载（别名 startOrReload）
$BIN apply moond.json --env production

# 直接对配置文件执行全生命周期操作
$BIN reload moond.json --only api
$BIN stop moond.json
$BIN delete moond.json
```

### 环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `MOOND_HOME` | `~/.moond` | 存放 `token`、`state.json`、`daemon.pid` 与 `logs/` |
| `MOOND_PORT` | `19876` | 本机 HTTP 控制面监听端口（绑定 `127.0.0.1`） |

## 项目结构

```text
.
├── moon.mod                # MoonBit 模块配置（preferred_target = "native"）
├── src/
│   ├── sys/                # 薄 C FFI 层（setsid / getpid / kill_group / RSS & CPU / 本地时间）
│   ├── protocol/           # 共享协议模型、路径、Cron/内存/配置解析器
│   ├── daemon/             # 监督器、生命周期、健康探针、日志轮转、文件监听与 HTTP 控制面
│   ├── cli/                # CLI 命令、客户端通信、格式化与 monit 面板
│   └── main/               # 极简可执行文件入口
├── examples/http-cluster/  # MoonBit 多实例 HTTP 服务实战示例
├── test_e2e.sh             # 端到端集成测试脚本
├── site/                   # Astro 官网与文档站（部署至 GitHub Pages）
└── .github/workflows/      # CI、Release 与 GitHub Pages 自动工作流
```

## 运行测试

```bash
bash test_e2e.sh
```

## 官网与文档站

完整文档（快速开始、CLI 参考、架构设计与项目定位）位于 [`site/`](https://github.com/wsafight/moond/tree/main/site) 目录，基于 Astro 构建并配置了 GitHub Pages 自动部署：

```bash
cd site
pnpm install
pnpm run dev
```

## License

MIT
