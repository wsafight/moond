#!/usr/bin/env bash
set -Eeuo pipefail

EXAMPLE_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$EXAMPLE_DIR/../.." && pwd)"
MOOND_BIN="${MOOND_BIN:-$ROOT_DIR/_build/native/debug/build/main/main.exe}"
EXAMPLE_BIN="$EXAMPLE_DIR/_build/native/debug/build/http_cluster_example.exe"

if [ ! -x "$MOOND_BIN" ]; then
  echo "FAIL: moond binary not found or not executable: $MOOND_BIN" >&2
  echo "Build it first: moon build --target native" >&2
  exit 1
fi
if [ ! -x "$EXAMPLE_BIN" ]; then
  echo "FAIL: example binary not found or not executable: $EXAMPLE_BIN" >&2
  echo "Build it first: (cd examples/http-cluster && moon build --target native)" >&2
  exit 1
fi
command -v curl >/dev/null 2>&1 || {
  echo "FAIL: curl is required for the HTTP smoke test." >&2
  exit 1
}
command -v python3 >/dev/null 2>&1 || {
  echo "FAIL: python3 is required to allocate loopback ports." >&2
  exit 1
}

pick_daemon_port() {
  python3 - <<'PY'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
}

pick_http_pair() {
  python3 - "$MOOND_PORT" <<'PY'
import socket
import sys

daemon_port = int(sys.argv[1])
for _ in range(1000):
    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    probe.bind(("127.0.0.1", 0))
    base = probe.getsockname()[1]
    probe.close()
    if base >= 65535 or daemon_port in (base, base + 1):
        continue
    first = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    second = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        first.bind(("127.0.0.1", base))
        second.bind(("127.0.0.1", base + 1))
    except OSError:
        pass
    else:
        print(base)
        break
    finally:
        first.close()
        second.close()
else:
    raise SystemExit("could not reserve two consecutive loopback ports")
PY
}

RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/moond-http-cluster-smoke.XXXXXX")"
export MOOND_HOME="$(mktemp -d "$RUN_DIR/home.XXXXXX")"
export MOOND_PORT="$(pick_daemon_port)"
HTTP_BASE_PORT="$(pick_http_pair)"
CONFIG="$RUN_DIR/moond-smoke.json"

python3 - "$EXAMPLE_DIR/moond.json" "$CONFIG" "$HTTP_BASE_PORT" "$EXAMPLE_BIN" "$EXAMPLE_DIR" <<'PY'
import json
import sys

source, destination, port, binary, cwd = sys.argv[1:]
with open(source, encoding="utf-8") as f:
    config = json.load(f)
app = config["apps"][0]
app["cmd"] = binary
app["cwd"] = cwd
app["env"]["PORT"] = port
# Offset ports by MOOND_INSTANCE_ID on every OS for a deterministic smoke test.
app["env"]["REUSE_PORT"] = "0"
with open(destination, "w", encoding="utf-8") as f:
    json.dump(config, f, indent=2)
PY

cleanup() {
  local status=$?
  trap - ERR EXIT INT TERM
  "$MOOND_BIN" kill >/dev/null 2>&1 || true
  local i output daemon_stopped=0
  for ((i = 0; i < 100; i++)); do
    output="$("$MOOND_BIN" ls 2>&1 || true)"
    if printf '%s\n' "$output" | grep -q "not running"; then
      daemon_stopped=1
      break
    fi
    sleep 0.1
  done
  if [ "$daemon_stopped" -ne 1 ]; then
    echo "WARNING: isolated daemon did not stop within 10s; preserving its state." >&2
    status=1
  fi
  if [ "$status" -eq 0 ]; then
    rm -rf -- "$RUN_DIR"
  else
    echo "HTTP cluster smoke failed; isolated state preserved at $MOOND_HOME" >&2
    echo "Temporary config: $CONFIG" >&2
    "$MOOND_BIN" ls || true
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

echo "Starting http-cluster with HTTP ports $HTTP_BASE_PORT and $((HTTP_BASE_PORT + 1))"
"$MOOND_BIN" start "$CONFIG"

for ((i = 0; i < 100; i++)); do
  COUNT=$("$MOOND_BIN" ls | awk '$1 == "http-cluster" { n++ } END { print n + 0 }')
  [ "$COUNT" -eq 2 ] && break
  sleep 0.2
done
if [ "$COUNT" -ne 2 ]; then
  echo "FAIL: expected exactly 2 http-cluster instances, got $COUNT" >&2
  exit 1
fi

verify_worker() {
  local port=$1 worker=$2 body i
  for ((i = 0; i < 100; i++)); do
    if body=$(curl -fsS "http://127.0.0.1:${port}/hello" 2>/dev/null); then
      if printf '%s' "$body" | grep -q "\"worker\":${worker}"; then
        echo "HTTP 127.0.0.1:${port}/hello -> $body"
        return 0
      fi
    fi
    sleep 0.2
  done
  echo "FAIL: worker $worker did not answer on port $port" >&2
  "$MOOND_BIN" logs http-cluster || true
  "$MOOND_BIN" logs http-cluster --err || true
  return 1
}

verify_worker "$HTTP_BASE_PORT" 0
verify_worker "$((HTTP_BASE_PORT + 1))" 1
"$MOOND_BIN" delete http-cluster
"$MOOND_BIN" kill
echo "HTTP cluster example smoke passed."
