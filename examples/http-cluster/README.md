# MoonBit HTTP Cluster 示例

演示如何使用 `moond` 托管一个基于 `moonbitlang/core/async/http` 的多实例 MoonBit HTTP 服务。

## 构建示例服务

```bash
cd examples/http-cluster
moon build --target native
```

## 使用 `moond` 启动多实例

```bash
# 使用项目根目录编译好的 moond
../../_build/native/debug/build/main/main.exe start moond.json
../../_build/native/debug/build/main/main.exe ls
```

- **macOS / 本地开发（`REUSE_PORT=0`）**：各 worker 自动按 `PORT + MOOND_INSTANCE_ID` 监听 `8080`、`8081`。
- **Linux 生产环境（`REUSE_PORT=1`）**：将 `moond.json` 中 `REUSE_PORT` 改为 `"1"`，所有 worker 通过 `reuse_port_lb=true` 共享同一端口 `8080`，由 Linux 内核进行多核连接负载均衡。

## 验证请求与滚动重启

```bash
curl -i http://127.0.0.1:8080/hello
curl -i http://127.0.0.1:8081/hello

# 动态扩容到 4 实例
../../_build/native/debug/build/main/main.exe scale http-cluster 4

# 零停机滚动重启
../../_build/native/debug/build/main/main.exe reload http-cluster
```
