#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="${BIN:-$ROOT_DIR/_build/native/debug/build/main/main.exe}"
export MOOND_HOME="${MOOND_HOME:-$ROOT_DIR/_build/test-moond-home}"
export MOOND_PORT="${MOOND_PORT:-29876}"
TMP_CFG="$ROOT_DIR/_build/test-moond-config.json"

cleanup() {
  "$BIN" kill >/dev/null 2>&1 || true
  rm -rf "$MOOND_HOME" "$TMP_CFG"
}
trap cleanup EXIT

rm -rf "$MOOND_HOME" "$TMP_CFG"

echo "=== 1. version ==="
"$BIN" version

echo "=== 2. start with -e env + MOOND_INSTANCE_ID injection (2 instances) ==="
"$BIN" start --name envdemo -i 2 -e GREETING=moonbit --restart-delay 150 -- /bin/sh -c 'echo "app=$MOOND_APP_NAME id=$MOOND_INSTANCE_ID total=$MOOND_INSTANCES greeting=$GREETING pid=$$"; sleep 30'
sleep 0.3

echo "=== 3. auth check (401 without token, 200 with token) ==="
HTTP_NO_AUTH=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${MOOND_PORT}/apps")
if [ "$HTTP_NO_AUTH" != "401" ]; then
  echo "FAIL: expected 401 without token, got $HTTP_NO_AUTH"
  exit 1
fi
TOKEN=$(cat "$MOOND_HOME/token" | tr -d '\n\r')
HTTP_WITH_AUTH=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer ${TOKEN}" "http://127.0.0.1:${MOOND_PORT}/apps")
if [ "$HTTP_WITH_AUTH" != "200" ]; then
  echo "FAIL: expected 200 with token, got $HTTP_WITH_AUTH"
  exit 1
fi
echo "Auth check passed (401 without token, 200 with token)"

echo "=== 4. verify env & instance id in logs ==="
LOGS=$("$BIN" logs envdemo -n 10)
echo "$LOGS"
echo "$LOGS" | grep -q "app=envdemo id=0 total=2 greeting=moonbit"
echo "$LOGS" | grep -q "app=envdemo id=1 total=2 greeting=moonbit"

echo "=== 5. crash backoff & max-restarts -> errored ==="
"$BIN" start --name crasher --max-restarts 2 --restart-delay 100 --min-uptime 5000 -- /bin/sh -c 'echo "crashing"; exit 1'
sleep 0.8
OUT_CRASH=$("$BIN" ls)
echo "$OUT_CRASH"
echo "$OUT_CRASH" | grep -E "crasher.*errored"

echo "=== 6. min-uptime resets consecutive crash counter ==="
"$BIN" start --name stablecrash --max-restarts 1 --restart-delay 100 --min-uptime 250 -- /bin/sh -c 'echo "tick $$"; sleep 0.35; exit 1'
sleep 1.2
OUT_STABLE=$("$BIN" ls)
echo "$OUT_STABLE"
if echo "$OUT_STABLE" | grep -E "stablecrash.*errored"; then
  echo "FAIL: stablecrash should NOT be errored because uptime >= min_uptime"
  exit 1
fi
"$BIN" delete crasher
"$BIN" delete stablecrash

echo "=== 7. log rotation when >= max_log_bytes ==="
"$BIN" start --name rotapp --max-log-bytes 32 -- /bin/sh -c 'echo "0123456789012345678901234567890123456789"; sleep 30'
sleep 0.3
"$BIN" restart rotapp
sleep 0.3
if [ ! -f "$MOOND_HOME/logs/rotapp-0.out.log.1" ]; then
  echo "FAIL: expected rotated log file rotapp-0.out.log.1"
  exit 1
fi
echo "Log rotation verified: rotapp-0.out.log.1 exists"
"$BIN" delete rotapp

echo "=== 8. logs -f (follow) and flush ==="
"$BIN" start --name ticker -- /bin/sh -c 'echo "line-1"; sleep 0.3; echo "line-2"; sleep 30'
sleep 0.15
FOLLOW_OUT=$(mktemp)
"$BIN" logs ticker -f > "$FOLLOW_OUT" 2>&1 &
FOLLOW_PID=$!
sleep 0.7
kill -TERM "$FOLLOW_PID" 2>/dev/null || true
wait "$FOLLOW_PID" 2>/dev/null || true
cat "$FOLLOW_OUT"
grep -q "line-2" "$FOLLOW_OUT"
rm -f "$FOLLOW_OUT"

"$BIN" flush ticker
if [ -s "$MOOND_HOME/logs/ticker-0.out.log" ]; then
  echo "FAIL: expected ticker-0.out.log to be empty after flush"
  exit 1
fi
echo "logs -f and flush verified"
"$BIN" delete ticker

echo "=== 9. declarative moond.json config start ==="
cat > "$TMP_CFG" <<'EOF'
{
  "apps": [
    {
      "name": "cfg-a",
      "cmd": "/bin/sh",
      "args": ["-c", "echo cfg-a:$ROLE; sleep 30"],
      "env": { "ROLE": "api" },
      "instances": 1
    },
    {
      "name": "cfg-b",
      "cmd": "/bin/sh",
      "args": ["-c", "echo cfg-b:$ROLE; sleep 30"],
      "env": { "ROLE": "worker" },
      "instances": 2
    }
  ]
}
EOF
"$BIN" start "$TMP_CFG"
sleep 0.3
"$BIN" ls
"$BIN" logs cfg-a | grep -q "cfg-a:api"
"$BIN" logs cfg-b | grep -q "cfg-b:worker"

echo "=== 10. save -> kill -> resurrect ==="
"$BIN" save
"$BIN" kill
sleep 0.3
"$BIN" ls | grep -q "not running"
"$BIN" resurrect
sleep 0.4
OUT_RES=$("$BIN" ls)
echo "$OUT_RES"
echo "$OUT_RES" | grep -q "envdemo"
echo "$OUT_RES" | grep -q "cfg-a"
echo "$OUT_RES" | grep -q "cfg-b"

echo "=== 11. ls --json & describe ==="
LS_JSON=$("$BIN" ls --json)
echo "$LS_JSON" | grep -q '"rss_bytes"'
echo "$LS_JSON" | grep -q '"cpu_ms"'
DESC_OUT=$("$BIN" describe envdemo)
echo "$DESC_OUT" | grep -q '"GREETING":"moonbit"'
echo "ls --json and describe verified"

echo "=== 12. scale up & scale down ==="
"$BIN" scale envdemo 3
sleep 0.3
CNT_UP=$("$BIN" ls | grep -c "^envdemo ")
if [ "$CNT_UP" != "3" ]; then
  echo "FAIL: expected 3 envdemo instances after scale up, got $CNT_UP"
  exit 1
fi
"$BIN" scale envdemo 1
sleep 0.3
CNT_DOWN=$("$BIN" ls | grep -c "^envdemo ")
if [ "$CNT_DOWN" != "1" ]; then
  echo "FAIL: expected 1 envdemo instance after scale down, got $CNT_DOWN"
  exit 1
fi
echo "scale verified (2 -> 3 -> 1)"

echo "=== 13. rolling reload ==="
"$BIN" reload cfg-b --wait-ms 150
sleep 0.3
CNT_RELOAD=$("$BIN" ls | grep -c "^cfg-b ")
if [ "$CNT_RELOAD" != "2" ]; then
  echo "FAIL: expected 2 cfg-b instances after reload, got $CNT_RELOAD"
  exit 1
fi
echo "rolling reload verified"

echo "=== 14. startup templates ==="
"$BIN" startup systemd | grep -q "ExecStart="
"$BIN" startup launchd | grep -q "io.moond.daemon"
echo "startup templates verified"

echo "=== 15. stderr logs (--err) & stop -> restart lifecycle ==="
"$BIN" start --name errapp -- /bin/sh -c 'echo "stdout-line"; echo "stderr-line" 1>&2; sleep 30'
sleep 0.3
"$BIN" logs errapp --err | grep -q "stderr-line"
"$BIN" stop errapp
sleep 0.2
"$BIN" ls | grep "^errapp " | grep -q "stopped"
"$BIN" restart errapp
sleep 0.3
"$BIN" ls | grep "^errapp " | grep -q "online"
"$BIN" delete errapp
echo "stderr logs and stop/restart lifecycle verified"

echo "=== 16. error handling & edge cases ==="
expect_fail() {
  if "$@" >/dev/null 2>&1; then
    echo "FAIL: expected command to fail: $*"
    exit 1
  fi
}
# Duplicate start
expect_fail "$BIN" start --name envdemo -- /bin/sh -c 'sleep 10'
# Missing app operations
expect_fail "$BIN" stop nonexistent-app
expect_fail "$BIN" restart nonexistent-app
expect_fail "$BIN" reload nonexistent-app
expect_fail "$BIN" scale nonexistent-app 2
expect_fail "$BIN" delete nonexistent-app
expect_fail "$BIN" describe nonexistent-app
# Invalid scale counts
expect_fail "$BIN" scale envdemo 0
expect_fail "$BIN" scale envdemo -2
# Malformed JSON config
BAD_CFG="$ROOT_DIR/_build/test-bad-config.json"
echo '{"apps": "invalid"}' > "$BAD_CFG"
expect_fail "$BIN" start "$BAD_CFG"
rm -f "$BAD_CFG"
echo "error handling and edge cases verified"

echo "=== 17. global flush (all apps) ==="
"$BIN" flush
if [ -s "$MOOND_HOME/logs/cfg-a-0.out.log" ]; then
  echo "FAIL: expected cfg-a-0.out.log to be empty after global flush"
  exit 1
fi
echo "global flush verified"

echo "=== 18. --watch file change auto-reload ==="
WATCH_FILE="$ROOT_DIR/_build/test-watch-target.txt"
echo "v1" > "$WATCH_FILE"
"$BIN" start --name watchapp --watch "$WATCH_FILE" --watch-delay 150 -- /bin/sh -c "cat \"$WATCH_FILE\"; sleep 30"
sleep 0.4
"$BIN" logs watchapp | grep -q "v1"
PID_BEFORE=$("$BIN" ls | awk '/^watchapp / {print $3}')
echo "v2-updated" > "$WATCH_FILE"
sleep 1.2
"$BIN" logs watchapp | grep -q "v2-updated"
PID_AFTER=$("$BIN" ls | awk '/^watchapp / {print $3}')
if [ "$PID_BEFORE" = "$PID_AFTER" ] || [ -z "$PID_AFTER" ]; then
  echo "FAIL: expected watchapp PID to change after file modification ($PID_BEFORE -> $PID_AFTER)"
  exit 1
fi
"$BIN" delete watchapp
rm -f "$WATCH_FILE"
echo "--watch auto-reload verified ($PID_BEFORE -> $PID_AFTER)"

echo "=== 19. config file lifecycle (start --only --env, apply/startOrReload, stop, reload, delete) ==="
LIFECYCLE_CFG="$ROOT_DIR/_build/test-lifecycle-config.json"
cat > "$LIFECYCLE_CFG" <<'EOF'
{
  "apps": [
    {
      "name": "lc-api",
      "cmd": "/bin/sh",
      "args": ["-c", "echo lc-api:$ENV_NAME; sleep 30"],
      "env": { "ENV_NAME": "dev" },
      "env_production": { "ENV_NAME": "prod" },
      "instances": 1
    },
    {
      "name": "lc-worker",
      "cmd": "/bin/sh",
      "args": ["-c", "echo lc-worker:$ENV_NAME; sleep 30"],
      "env": { "ENV_NAME": "dev" },
      "env_production": { "ENV_NAME": "prod" },
      "instances": 1
    }
  ]
}
EOF
"$BIN" start "$LIFECYCLE_CFG" --only lc-api --env production
sleep 0.3
"$BIN" logs lc-api | grep -q "lc-api:prod"
if "$BIN" ls | grep -q "^lc-worker "; then
  echo "FAIL: lc-worker should not have started with --only lc-api"
  exit 1
fi
# apply (startOrReload) should reload lc-api and start missing lc-worker
"$BIN" apply "$LIFECYCLE_CFG" --env production --wait 100
sleep 0.3
"$BIN" logs lc-worker | grep -q "lc-worker:prod"
"$BIN" stop "$LIFECYCLE_CFG" --only lc-worker
sleep 0.2
"$BIN" ls | grep "^lc-worker " | grep -q "stopped"
"$BIN" reload "$LIFECYCLE_CFG" --only lc-api --wait 100
"$BIN" delete "$LIFECYCLE_CFG"
rm -f "$LIFECYCLE_CFG"
echo "config file lifecycle verified"

echo "=== 20. --time timestamped logs & --merge-logs ==="
"$BIN" start --name logfeat -i 2 --merge-logs --time -- /bin/sh -c 'echo "hello-from-$MOOND_INSTANCE_ID"; sleep 30'
sleep 0.4
if [ ! -f "$MOOND_HOME/logs/logfeat.out.log" ]; then
  echo "FAIL: expected merged log file logfeat.out.log"
  exit 1
fi
LOGFEAT_OUT=$("$BIN" logs logfeat)
echo "$LOGFEAT_OUT" | grep -qE '\[20[0-9]{2}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\] hello-from-'
"$BIN" delete logfeat
echo "--time and --merge-logs verified"

echo "=== 21. apply hot-update (env & instances sync) ==="
HOT_CFG="$ROOT_DIR/_build/test-hot-apply.json"
cat > "$HOT_CFG" <<'EOF'
{
  "apps": [
    {
      "name": "hotapp",
      "cmd": "/bin/sh",
      "args": ["-c", "echo ver=$VER id=$MOOND_INSTANCE_ID; sleep 30"],
      "env": { "VER": "1" },
      "instances": 1
    }
  ]
}
EOF
"$BIN" apply "$HOT_CFG"
sleep 0.3
"$BIN" logs hotapp | grep -q "ver=1"
cat > "$HOT_CFG" <<'EOF'
{
  "apps": [
    {
      "name": "hotapp",
      "cmd": "/bin/sh",
      "args": ["-c", "echo ver=$VER id=$MOOND_INSTANCE_ID; sleep 30"],
      "env": { "VER": "2" },
      "instances": 2
    }
  ]
}
EOF
"$BIN" apply "$HOT_CFG"
sleep 0.4
"$BIN" logs hotapp | grep -q "ver=2"
HOT_CNT=$("$BIN" ls | grep -c "^hotapp ")
if [ "$HOT_CNT" != "2" ]; then
  echo "FAIL: expected 2 hotapp instances after apply hot-update, got $HOT_CNT"
  exit 1
fi
"$BIN" delete hotapp
rm -f "$HOT_CFG"
echo "apply hot-update verified (VER 1->2, instances 1->2)"

echo "=== 22. monit --once ==="
MONIT_OUT=$("$BIN" monit --once)
echo "$MONIT_OUT" | grep -q "moond monit"
echo "$MONIT_OUT" | grep -q "Summary:"
echo "$MONIT_OUT" | grep -q "HEALTH"
echo "monit --once verified"

echo "=== 23. --max-memory-restart guard ==="
"$BIN" start --name memguard --max-memory-restart 1K -- /bin/sh -c 'sleep 30'
sleep 2.2
MEM_DESC=$("$BIN" describe memguard)
echo "$MEM_DESC" | grep -q "max_memory:"
echo "$MEM_DESC" | grep -qE "restarts=[1-9]"
"$BIN" delete memguard
echo "--max-memory-restart guard verified"

echo "=== 24. --health-url probe ==="
"$BIN" start --name healthapp --health-url "http://127.0.0.1:${MOOND_PORT}/health" --health-interval 500 -- /bin/sh -c 'sleep 30'
sleep 1.4
"$BIN" describe healthapp | grep -q "health=healthy"
"$BIN" delete healthapp
echo "--health-url probe verified"

echo "=== 25. single instance target (name:id) & all shortcut ==="
"$BIN" scale envdemo 2
sleep 0.3
"$BIN" stop envdemo:0
sleep 0.2
"$BIN" ls | grep "^envdemo " | grep " 0 " | grep -q "stopped"
"$BIN" ls | grep "^envdemo " | grep " 1 " | grep -q "online"
"$BIN" restart envdemo:0
sleep 0.3
"$BIN" ls | grep "^envdemo " | grep " 0 " | grep -q "online"
"$BIN" stop all
sleep 0.2
"$BIN" restart all
sleep 0.3
"$BIN" delete all
sleep 0.2
"$BIN" ls | grep -q "No apps running"
echo "single instance (name:id) and all shortcut verified"

echo "=== 26. built-in TCP reverse proxy (--proxy-port) ==="
PROXY_PORT=$((MOOND_PORT + 100))
"$BIN" start --name proxyweb -i 2 --proxy-port "$PROXY_PORT" -- python3 -c '
import http.server, os
inst = os.environ.get("MOOND_INSTANCE_ID", "?")
port = int(os.environ.get("PORT", "0"))
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = f"worker={inst} port={port}\n".encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args): pass
http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
'
sleep 0.6
"$BIN" describe proxyweb | grep -q "tcp_proxy:"
RESP1=$(curl -s "http://127.0.0.1:${PROXY_PORT}/")
RESP2=$(curl -s "http://127.0.0.1:${PROXY_PORT}/")
ALL_PROXY_RESPS="${RESP1} ${RESP2}"
echo "Proxy responses: ${ALL_PROXY_RESPS}"
echo "$ALL_PROXY_RESPS" | grep -q "worker=0"
echo "$ALL_PROXY_RESPS" | grep -q "worker=1"
"$BIN" delete proxyweb
echo "built-in TCP reverse proxy verified"

echo "=== 27. Unix Domain Socket & Prometheus /metrics ==="
test -S "$MOOND_HOME/moond.sock"
curl -sf --unix-socket "$MOOND_HOME/moond.sock" http://localhost/health | grep -q '"ok":true'
"$BIN" metrics | grep -q "moond_up 1"
"$BIN" metrics | grep -q "moond_apps_total"
echo "UDS and Prometheus metrics verified"

echo "=== 28. --wait-ready signal & --alert-cmd & logs all --grep ==="
ALERT_OUT="$MOOND_HOME/alert.txt"
rm -f "$ALERT_OUT"
"$BIN" start --name readyapp --wait-ready -- /bin/sh -c '
  echo "READY_LOG_MARKER starting"
  curl -sf -X POST -H "Authorization: Bearer $MOOND_READY_TOKEN" -H "Content-Type: application/json" \
    -d "{\"name\":\"$MOOND_APP_NAME\",\"id\":$MOOND_INSTANCE_ID}" "$MOOND_READY_URL" >/dev/null
  sleep 30
'
sleep 0.6
"$BIN" describe readyapp | grep -q "ready=true"
"$BIN" reload readyapp --wait 3000
"$BIN" describe readyapp | grep -q "ready=true"
"$BIN" logs all --grep "READY_LOG_MARKER" | grep -q "READY_LOG_MARKER"
"$BIN" delete readyapp
"$BIN" start --name alertapp --max-restarts 1 --restart-delay 100 --alert-cmd "echo \$MOOND_EVENT:\$MOOND_APP_NAME > $ALERT_OUT" -- /bin/sh -c 'exit 1'
sleep 1.2
grep -q "crash_errored:alertapp" "$ALERT_OUT"
"$BIN" delete alertapp
echo "ready signal, alert hook, and logs all --grep verified"

echo "=== 29. async gzip log rotation (--log-compress) ==="
"$BIN" start --name gzapp --max-log-bytes 32 --log-compress -- /bin/sh -c 'echo "1234567890123456789012345678901234567890"; sleep 30'
sleep 0.5
"$BIN" restart gzapp
sleep 0.8
test -f "$MOOND_HOME/logs/gzapp-0.out.log.1.gz"
"$BIN" delete gzapp
echo "--log-compress verified"

echo "=== 30. moond init scaffold ==="
INIT_CFG="$MOOND_HOME/init-test.json"
rm -f "$INIT_CFG"
"$BIN" init "$INIT_CFG"
grep -q 'moond.schema.json' "$INIT_CFG"
grep -q '"proxy_port"' "$INIT_CFG"
if "$BIN" init "$INIT_CFG" 2>/dev/null; then
  echo "ERROR: init should refuse overwriting without --force"
  exit 1
fi
"$BIN" init "$INIT_CFG" --force
echo "moond init verified"

echo "=== 31. final kill ==="
"$BIN" kill
sleep 0.3
"$BIN" ls

echo "=== ALL E2E TESTS PASSED ==="
