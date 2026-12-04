# moond

[English](./README.md) | **简体中文**

面向 [MoonBit](https://www.moonbitlang.com/) 生态的轻量级原生进程管理器（Daemon & Cluster Supervisor）。

基于最新 MoonBit 标准库 `moonbitlang/core/async` 与 Native 后端构建，编译为**单个无外部运行时依赖的原生二进制**，负责拉起多个服务实例、崩溃退避重启、日志落盘轮转、本机 Token 鉴权控制面以及状态持久化恢复。

## 核心特性

- **单二进制架构**：同一个二进制同时承担 CLI 客户端与后台守护进程（`moond daemon`），执行 `moond start` 时自动脱离终端拉起后台守护进程。
- **多实例托管、滚动重启与动态扩缩容**：支持 `-i <n>`、`moond reload <name>` 逐实例零停机滚动重启、`moond scale <name> <n>` 动态扩缩容，并自动注入 `MOOND_APP_NAME`、`MOOND_INSTANCE_ID`、`MOOND_INSTANCES`。
- **稳定时长与指数退避重启**：支持 `--min-uptime`（稳定运行满阈值后清零连续崩溃计数）、`--restart-delay` 与 `--max-restarts`，停止时按进程组清理防止孤儿子进程残留。
- **实时指标与运维输出**：`moond ls` 展示每个实例的 RSS 内存与累计 CPU 时间，支持 `moond ls --json` 机器可读输出、`moond describe <name>` 详情查询与 `moond startup`（`systemd` / `launchd` 开机自启模板）。
- **控制面 Token 鉴权**：Daemon 启动时在 `MOOND_HOME/token` 生成 `0600` 权限随机令牌，所有控制面 API 均强制校验 `Authorization: Bearer <token>`。
- **声明式配置全生命周期与状态持久化**：支持对 `moond.json` 直接执行 `start` / `apply`（`startOrReload`）/ `reload` / `restart` / `stop` / `delete`，支持 `--only <name>` 与 `--env <profile>`（合并 `env_<profile>`），并提供 `save` / `resurrect`。
- **文件变化监听自动重载（`--watch`）**：支持 `--watch`、`--ignore-watch`、`--watch-delay` 监听二进制或目录变更，防抖后自动触发滚动重启。
- **增量日志追踪与运行时轮转**：`moond logs <name> -f` 按字节偏移增量读取，支持 `moond flush [name]` 与后台定期检查 `--max-log-bytes` 自动拷贝截断轮转（`.1`）。

## 快速开始

### 环境要求

- MoonBit 最新工具链（需包含 `moonbitlang/core/async`，本机已验证 `moon 0.1.20261126`）
- Native 后端 C 编译器（macOS / Linux）

### 构建

```bash
moon build --target native
# 产物位置：_build/native/debug/build/main/main.exe
```

### 基本用法

```bash
BIN=./_build/native/debug/build/main/main.exe

# 启动 2 个实例并传入环境变量（会自动拉起后台 daemon）
$BIN start --name demo -i 2 -e PORT=8080 -- /bin/sh -c 'echo "worker $MOOND_INSTANCE_ID/$MOOND_INSTANCES"; sleep 60'

# 查看所有托管进程（支持 --json）与单应用详情
$BIN ls
$BIN ls --json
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
│   ├── sys/                # 薄 C FFI 层（setsid / getpid / kill_group / RSS & CPU 指标）
│   ├── protocol/           # CLI 与 Daemon 通信协议、路径与配置模型
│   ├── daemon/             # 进程监督器、滚动重启、扩缩容、运行时日志轮转与 HTTP 控制面
│   └── main/               # 单二进制 CLI 入口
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

完整文档（快速开始、CLI 参考、架构设计与项目定位）位于 [`site/`](./site/) 目录，基于 Astro 构建并配置了 GitHub Pages 自动部署：

```bash
cd site
pnpm install
pnpm run dev
```

## License

MIT
