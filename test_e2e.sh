#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
DEFAULT_BIN="$ROOT_DIR/_build/native/debug/build/main/main.exe"

if [ -n "${BIN:-}" ]; then
  echo "WARNING: using BIN override '$BIN'; skipping moon build." >&2
else
  command -v moon >/dev/null 2>&1 || {
    echo "FAIL: moon was not found on PATH (or set BIN to a moond binary)." >&2
    exit 1
  }
  echo "Building moond (native debug) before E2E..."
  (cd "$ROOT_DIR" && moon build --target native)
  BIN="$DEFAULT_BIN"
fi

if [ ! -x "$BIN" ]; then
  echo "FAIL: moond binary is not executable: $BIN" >&2
  exit 1
fi
if [[ "$BIN" != */* ]]; then
  BIN="$(command -v "$BIN")"
else
  BIN="$(cd "$(dirname "$BIN")" && pwd)/$(basename "$BIN")"
fi

command -v python3 >/dev/null 2>&1 || {
  echo "FAIL: python3 is required to allocate random loopback ports." >&2
  exit 1
}

pick_free_port() {
  python3 - <<'PY'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
}

pick_proxy_port() {
  python3 - "$MOOND_PORT" <<'PY'
import socket
import sys

daemon_port = int(sys.argv[1])
for _ in range(1000):
    proxy = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        proxy.bind(("0.0.0.0", 0))
        port = proxy.getsockname()[1]
        if port + 2 > 65535 or daemon_port in (port, port + 1, port + 2):
            continue
        workers = [socket.socket(socket.AF_INET, socket.SOCK_STREAM) for _ in range(2)]
        try:
            workers[0].bind(("127.0.0.1", port + 1))
            workers[1].bind(("127.0.0.1", port + 2))
        except OSError:
            pass
        else:
            print(port)
            break
        finally:
            for worker in workers:
                worker.close()
    except OSError:
        pass
    finally:
        proxy.close()
else:
    raise SystemExit("could not reserve proxy and two consecutive worker ports")
PY
}

# Every run gets a fresh directory. Never reuse or remove a caller's MOOND_HOME.
RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/moond-e2e.XXXXXX")"
printf 'moond-e2e\n' > "$RUN_DIR/.owned-by-test-e2e"
export MOOND_HOME="$(mktemp -d "$RUN_DIR/home.XXXXXX")"
export MOOND_PORT="$(pick_free_port)"
TMP_CFG="$RUN_DIR/moond-config.json"
FOLLOW_PID=""
PG_CHILD_PID=""

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

on_error() {
  local status=$1 line=$2 command=$3
  echo "FAIL: command exited ${status} at test_e2e.sh:${line}: ${command}" >&2
}

cleanup() {
  local status=$?
  trap - ERR EXIT INT TERM

  if [ -n "$FOLLOW_PID" ]; then
    kill -TERM "$FOLLOW_PID" >/dev/null 2>&1 || true
    wait "$FOLLOW_PID" >/dev/null 2>&1 || true
  fi
  "$BIN" kill >/dev/null 2>&1 || true
  local daemon_stopped=0 output i
  for ((i = 0; i < 100; i++)); do
    output="$("$BIN" ls 2>&1 || true)"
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
  if [ -n "$PG_CHILD_PID" ] && kill -0 "$PG_CHILD_PID" >/dev/null 2>&1; then
    kill -KILL "$PG_CHILD_PID" >/dev/null 2>&1 || true
  fi

  if [ "$status" -eq 0 ]; then
    rm -rf -- "$RUN_DIR"
  else
    echo "" >&2
    echo "E2E failed; preserving its isolated state and logs at:" >&2
    echo "  $MOOND_HOME" >&2
    echo "Temporary test files: $RUN_DIR" >&2
    echo "Inspect with:" >&2
    echo "  MOOND_HOME='$MOOND_HOME' MOOND_PORT='$MOOND_PORT' '$BIN' ls" >&2
    echo "Remove only this directory after inspection:" >&2
    echo "  rm -rf -- '$RUN_DIR'" >&2
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

app_count() {
  "$BIN" ls | awk -v app="$1" '$1 == app { n++ } END { print n + 0 }'
}

app_pids() {
  "$BIN" ls | awk -v app="$1" '$1 == app && $3 ~ /^[0-9]+$/ { print $3 }' | sort -n
}

wait_daemon_stopped() {
  local output i
  for ((i = 0; i < 100; i++)); do
    output="$("$BIN" ls 2>&1 || true)"
    if printf '%s\n' "$output" | grep -q "not running"; then
      printf '%s\n' "$output"
      return 0
    fi
    sleep 0.1
  done
  fail "daemon did not stop after kill; last ls output: $output"
}

wait_for_count() {
  local app=$1 expected=$2
  local actual i
  for ((i = 0; i < 100; i++)); do
    actual="$(app_count "$app")"
    if [ "$actual" -eq "$expected" ]; then
      return 0
    fi
    sleep 0.2
  done
  "$BIN" ls || true
  fail "expected $expected instances for '$app', got $actual"
}

wait_for_status_count() {
  local app=$1 status=$2 expected=$3
  local actual i output
  for ((i = 0; i < 100; i++)); do
    output="$("$BIN" ls)"
    actual="$(printf '%s\n' "$output" | awk -v app="$1" -v status="$2" \
      '$1 == app && $4 == status { n++ } END { print n + 0 }')"
    if [ "$actual" -eq "$expected" ] &&
       [ "$(printf '%s\n' "$output" | awk -v app="$1" '$1 == app { n++ } END { print n + 0 }')" -eq "$expected" ]; then
      printf '%s\n' "$output"
      return 0
    fi
    sleep 0.2
  done
  printf '%s\n' "$output"
  fail "expected $expected '$app' instance(s) with status '$status', got $actual"
}

wait_for_instance_status() {
  local app=$1 id=$2 expected=$3
  local i output actual
  for ((i = 0; i < 100; i++)); do
    output="$("$BIN" ls)"
    actual="$(printf '%s\n' "$output" | awk -v app="$app" -v id="$id" \
      '$1 == app && $2 == id { print $4; exit }')"
    if [ "$actual" = "$expected" ]; then
      return 0
    fi
    sleep 0.2
  done
  printf '%s\n' "$output"
  fail "expected '$app:$id' status '$expected', got '${actual:-missing}'"
}

wait_for_daemon_exit_best_effort() {
  local i output
  for ((i = 0; i < 100; i++)); do
    output="$("$BIN" ls 2>&1 || true)"
    if printf '%s\n' "$output" | grep -q "not running"; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

wait_for_reload_pids() {
  local app=$1 old_pids=$2 expected=$3
  local i new_pids count pid old_found
  for ((i = 0; i < 100; i++)); do
    new_pids="$(app_pids "$app")"
    count="$(printf '%s\n' "$new_pids" | awk 'NF { n++ } END { print n + 0 }')"
    if [ "$count" -eq "$expected" ] && [ -n "$new_pids" ]; then
      old_found=0
      while IFS= read -r pid; do
        [ -z "$pid" ] && continue
        if printf '%s\n' "$old_pids" | grep -Fxq "$pid"; then
          old_found=1
          break
        fi
      done <<< "$new_pids"
      if [ "$old_found" -eq 0 ]; then
        printf '%s\n' "$new_pids"
        return 0
      fi
    fi
    sleep 0.2
  done
  "$BIN" ls || true
  fail "reload '$app' did not replace all worker PIDs with $expected new instance(s)"
}

wait_for_describe_match() {
  local app=$1 pattern=$2 i output
  for ((i = 0; i < 150; i++)); do
    output="$("$BIN" describe "$app" 2>&1 || true)"
    if printf '%s\n' "$output" | grep -qE -- "$pattern"; then
      printf '%s\n' "$output"
      return 0
    fi
    sleep 0.2
  done
  printf '%s\n' "$output"
  fail "timed out waiting for 'describe $app' to match: $pattern"
}

assert_app_cwd() {
  local app=$1 expected=$2
  "$BIN" ls --json | python3 -c '
import json, os, sys
app_name, expected = sys.argv[1], sys.argv[2]
data = json.load(sys.stdin)
for app in data.get("apps", []):
    if app.get("name") == app_name:
        actual = app.get("cwd")
        if os.path.realpath(actual) != os.path.realpath(expected):
            raise SystemExit(f"{app_name} cwd mismatch: {actual!r} != {expected!r}")
        raise SystemExit(0)
raise SystemExit(f"{app_name} missing from ls --json")
' "$app" "$expected"
}

wait_for_log_text() {
  local app=$1 text=$2 i output
  for ((i = 0; i < 150; i++)); do
    output="$("$BIN" logs "$app" 2>/dev/null || true)"
    if printf '%s\n' "$output" | grep -Fq -- "$text"; then
      printf '%s\n' "$output"
      return 0
    fi
    sleep 0.2
  done
  printf '%s\n' "$output"
  fail "timed out waiting for '$app' log to contain: $text"
}

wait_pid_gone() {
  local pid=$1 i
  for ((i = 0; i < 100; i++)); do
    if ! kill -0 "$pid" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

wait_app_deleted() {
  local app=$1 old_pids=$2
  local i count pid all_gone
  for ((i = 0; i < 100; i++)); do
    count="$(app_count "$app")"
    all_gone=1
    for pid in $old_pids; do
      if kill -0 "$pid" >/dev/null 2>&1; then
        all_gone=0
        break
      fi
    done
    if [ "$count" -eq 0 ] && [ "$all_gone" -eq 1 ]; then
      return 0
    fi
    sleep 0.2
  done
  "$BIN" ls || true
  fail "'$app' still has $count ls row(s) or live worker PID(s): $old_pids"
}

assert_private_mode() {
  local expected=$1 path=$2 actual
  actual="$(stat -c '%a' "$path" 2>/dev/null || stat -f '%Lp' "$path")"
  if [ "$actual" != "$expected" ]; then
    fail "expected mode $expected on $path, got $actual"
  fi
}

wait_all_deleted() {
  local old_pids=$1
  local i output pid all_gone
  for ((i = 0; i < 100; i++)); do
    output="$("$BIN" ls)"
    if printf '%s\n' "$output" | grep -q "No apps running"; then
      all_gone=1
      for pid in $old_pids; do
        if kill -0 "$pid" >/dev/null 2>&1; then
          all_gone=0
          break
        fi
      done
      if [ "$all_gone" -eq 1 ]; then
        return 0
      fi
    fi
    sleep 0.2
  done
  printf '%s\n' "$output"
  fail "delete all did not remove every app/worker; PIDs: $old_pids"
}

echo "E2E isolation: MOOND_HOME=$MOOND_HOME MOOND_PORT=$MOOND_PORT"

echo "=== 1. version ==="
"$BIN" version

echo "=== 2. start with -e env + MOOND_INSTANCE_ID injection (2 instances) ==="
"$BIN" start --name envdemo -i 2 -e GREETING=moonbit --restart-delay 150 -- /bin/sh -c 'echo "app=$MOOND_APP_NAME id=$MOOND_INSTANCE_ID total=$MOOND_INSTANCES greeting=$GREETING pid=$$"; sleep 30'
sleep 0.3

echo "=== 3. auth check (401 without token, 200 with token) ==="
HTTP_NO_AUTH=""
for ((i = 0; i < 100; i++)); do
  HTTP_NO_AUTH=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${MOOND_PORT}/apps" || true)
  [ "$HTTP_NO_AUTH" = "401" ] && break
  sleep 0.1
done
if [ "$HTTP_NO_AUTH" != "401" ]; then
  echo "FAIL: expected 401 without token, got $HTTP_NO_AUTH"
  exit 1
fi
if "$BIN" daemon >"$RUN_DIR/second-daemon.log" 2>&1; then
  fail "a second daemon unexpectedly acquired the same MOOND_HOME"
fi
grep -q "another daemon is already using" "$RUN_DIR/second-daemon.log"
echo "daemon exclusive lock verified"
TOKEN=$(cat "$MOOND_HOME/token" | tr -d '\n\r')
HTTP_WITH_AUTH=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer ${TOKEN}" "http://127.0.0.1:${MOOND_PORT}/apps")
if [ "$HTTP_WITH_AUTH" != "200" ]; then
  echo "FAIL: expected 200 with token, got $HTTP_WITH_AUTH"
  exit 1
fi
echo "Auth check passed (401 without token, 200 with token)"
assert_private_mode 700 "$MOOND_HOME"
assert_private_mode 700 "$MOOND_HOME/logs"
assert_private_mode 600 "$MOOND_HOME/token"
assert_private_mode 600 "$MOOND_HOME/daemon.pid"
assert_private_mode 600 "$MOOND_HOME/daemon.lock"
echo "private home, log, token, PID, and lock permissions verified"

echo "=== 4. verify env & instance id in logs ==="
LOGS=$("$BIN" logs envdemo -n 10)
echo "$LOGS"
echo "$LOGS" | grep -q "app=envdemo id=0 total=2 greeting=moonbit"
echo "$LOGS" | grep -q "app=envdemo id=1 total=2 greeting=moonbit"

echo "=== 5. crash backoff & max-restarts -> errored ==="
"$BIN" start --name crasher -i 2 --max-restarts 2 --restart-delay 100 --min-uptime 5000 -- /bin/sh -c 'echo "crashing"; exit 1'
OUT_CRASH=$(wait_for_status_count crasher errored 2)
echo "$OUT_CRASH"
CRASH_CNT=$(app_count crasher)
if [ "$CRASH_CNT" -ne 2 ]; then
  fail "expected exactly 2 crasher instances, got $CRASH_CNT"
fi
echo "crash app instance count verified: 2"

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
FOLLOW_OUT="$RUN_DIR/ticker-follow.log"
"$BIN" logs ticker -f > "$FOLLOW_OUT" 2>&1 &
FOLLOW_PID=$!
sleep 0.7
kill -TERM "$FOLLOW_PID" 2>/dev/null || true
wait "$FOLLOW_PID" 2>/dev/null || true
FOLLOW_PID=""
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

echo "=== 10. save -> kill -> resurrect (with one stopped instance) ==="
"$BIN" stop cfg-b:0
"$BIN" save >/dev/null
# Existing files must be tightened too, not merely created with 0600.
chmod 644 "$MOOND_HOME/state.json"
"$BIN" save >/dev/null
assert_private_mode 600 "$MOOND_HOME/state.json"
"$BIN" kill
wait_daemon_stopped
"$BIN" resurrect
wait_for_instance_status cfg-b 0 stopped
wait_for_instance_status cfg-b 1 online
OUT_RES=$("$BIN" ls)
echo "$OUT_RES"
echo "$OUT_RES" | grep -q "envdemo"
echo "$OUT_RES" | grep -q "cfg-a"
echo "$OUT_RES" | grep -q "cfg-b"
echo "selective instance state restore verified"

echo "=== 11. ls --json & describe ==="
LS_JSON=$("$BIN" ls --json)
echo "$LS_JSON" | grep -q '"rss_bytes"'
echo "$LS_JSON" | grep -q '"cpu_ms"'
DESC_OUT=$("$BIN" describe envdemo)
echo "$DESC_OUT" | grep -q '"GREETING":"moonbit"'
echo "ls --json and describe verified"

echo "=== 12. scale up & scale down ==="
"$BIN" scale envdemo 3
wait_for_count envdemo 3
CNT_UP=$(app_count envdemo)
if [ "$CNT_UP" != "3" ]; then
  fail "expected 3 envdemo instances after scale up, got $CNT_UP"
fi
"$BIN" scale envdemo 1
wait_for_count envdemo 1
CNT_DOWN=$(app_count envdemo)
if [ "$CNT_DOWN" != "1" ]; then
  fail "expected 1 envdemo instance after scale down, got $CNT_DOWN"
fi
echo "scale verified (2 -> 3 -> 1)"

echo "=== 13. rolling reload ==="
wait_for_count cfg-b 2
"$BIN" restart cfg-b:0 >/dev/null
wait_for_instance_status cfg-b 0 online
OLD_CFG_B_PIDS=$(app_pids cfg-b)
if [ "$(printf '%s\n' "$OLD_CFG_B_PIDS" | awk 'NF { n++ } END { print n + 0 }')" -ne 2 ]; then
  fail "expected 2 live cfg-b PIDs before reload, got: $OLD_CFG_B_PIDS"
fi
"$BIN" reload cfg-b --wait-ms 150
NEW_CFG_B_PIDS=$(wait_for_reload_pids cfg-b "$OLD_CFG_B_PIDS" 2)
CNT_RELOAD=$(app_count cfg-b)
if [ "$CNT_RELOAD" != "2" ]; then
  fail "expected 2 cfg-b instances after reload, got $CNT_RELOAD"
fi
echo "rolling reload verified (PIDs: $OLD_CFG_B_PIDS -> $NEW_CFG_B_PIDS; instances=2)"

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
ERRAPP_PIDS=$(app_pids errapp)
"$BIN" delete errapp
wait_app_deleted errapp "$ERRAPP_PIDS"
echo "stderr logs, stop/restart lifecycle, and delete process cleanup verified"

echo "=== 15b. cleanup after group leader exits during restart backoff ==="
PG_CHILD_FILE="$RUN_DIR/pg-child.pid"
"$BIN" start --name pgorphan --kill-timeout 300 --restart-delay 5000 --max-restarts 10 \
  -e "PG_CHILD_FILE=$PG_CHILD_FILE" -- \
  /bin/sh -c 'sleep 30 & echo $! > "$PG_CHILD_FILE"; exit 0' >/dev/null
for ((i = 0; i < 100; i++)); do
  [ -s "$PG_CHILD_FILE" ] && break
  sleep 0.05
done
[ -s "$PG_CHILD_FILE" ] || fail "pgorphan did not write its child PID"
PG_CHILD_PID="$(cat "$PG_CHILD_FILE")"
wait_for_status_count pgorphan restarting 1 >/dev/null
"$BIN" delete pgorphan >/dev/null
if ! wait_pid_gone "$PG_CHILD_PID"; then
  ps -o pid=,ppid=,pgid=,stat=,command= -p "$PG_CHILD_PID" || true
  fail "descendant $PG_CHILD_PID survived deletion after its group leader exited"
fi
PG_CHILD_PID=""
echo "exited-leader process-group cleanup verified"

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
BAD_CFG="$RUN_DIR/test-bad-config.json"
echo '{"apps": "invalid"}' > "$BAD_CFG"
expect_fail "$BIN" start "$BAD_CFG"
rm -f "$BAD_CFG"
# Missing log option values must not silently print unfiltered logs.
expect_fail "$BIN" logs envdemo -n
expect_fail "$BIN" logs envdemo --grep
# An executable whose name ends in .json remains a command when it has args.
JSON_CMD="$RUN_DIR/json-command.json"
cat > "$JSON_CMD" <<'EOF'
#!/bin/sh
echo "json-command:$1"
sleep 30
EOF
chmod +x "$JSON_CMD"
"$BIN" start --name jsonargs "$JSON_CMD" arg-one >/dev/null
wait_for_log_text jsonargs "json-command:arg-one" >/dev/null
"$BIN" delete jsonargs >/dev/null
rm -f "$JSON_CMD"
echo "error handling and edge cases verified"

echo "=== 17. global flush (all apps) ==="
"$BIN" flush
if [ -s "$MOOND_HOME/logs/cfg-a-0.out.log" ]; then
  echo "FAIL: expected cfg-a-0.out.log to be empty after global flush"
  exit 1
fi
echo "global flush verified"

echo "=== 18. --watch file change auto-reload ==="
WATCH_FILE="$RUN_DIR/test-watch-target.txt"
echo "v1" > "$WATCH_FILE"
"$BIN" start --name watchapp --watch "$WATCH_FILE" --watch-delay 150 -- /bin/sh -c "cat \"$WATCH_FILE\"; sleep 30"
sleep 0.4
"$BIN" logs watchapp | grep -q "v1"
PID_BEFORE=$(app_pids watchapp)
echo "v2-updated" > "$WATCH_FILE"
wait_for_log_text watchapp "v2-updated" >/dev/null
PID_AFTER=$(app_pids watchapp)
if [ "$PID_BEFORE" = "$PID_AFTER" ] || [ -z "$PID_AFTER" ]; then
  echo "FAIL: expected watchapp PID to change after file modification ($PID_BEFORE -> $PID_AFTER)"
  exit 1
fi
"$BIN" delete watchapp
rm -f "$WATCH_FILE"
echo "--watch auto-reload verified ($PID_BEFORE -> $PID_AFTER)"

echo "=== 19. config file lifecycle (start --only --env, apply/startOrReload, stop, reload, delete) ==="
LIFECYCLE_DIR="$RUN_DIR/lifecycle"
LIFECYCLE_CFG="$LIFECYCLE_DIR/moond.json"
mkdir -p "$LIFECYCLE_DIR/work"
cat > "$LIFECYCLE_CFG" <<'EOF'
{
  "apps": [
    {
      "name": "lc-api",
      "cmd": "/bin/sh",
      "args": ["-c", "echo lc-api:$ENV_NAME; sleep 30"],
      "env": { "ENV_NAME": "dev" },
      "env_production": { "ENV_NAME": "prod" },
      "cwd": "work",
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
expect_fail "$BIN" start "$LIFECYCLE_CFG" --env production --env FOO=bar
"$BIN" start "$LIFECYCLE_CFG" --only lc-api --env production
sleep 0.3
"$BIN" logs lc-api | grep -q "lc-api:prod"
assert_app_cwd lc-api "$LIFECYCLE_DIR/work"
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
(
  cd "$LIFECYCLE_DIR"
  "$BIN" start --name lc-cli-cwd --cwd work -- /bin/sh -c 'sleep 30' >/dev/null
)
assert_app_cwd lc-cli-cwd "$LIFECYCLE_DIR/work"
"$BIN" delete lc-cli-cwd >/dev/null
rm -f "$LIFECYCLE_CFG"
echo "config file lifecycle and caller-relative CLI --cwd verified"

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
HOT_CFG="$RUN_DIR/test-hot-apply.json"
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
wait_for_count hotapp 2
HOT_CNT=$(app_count hotapp)
if [ "$HOT_CNT" != "2" ]; then
  fail "expected 2 hotapp instances after apply hot-update, got $HOT_CNT"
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
MEM_DESC=$(wait_for_describe_match memguard "restarts=[1-9]")
echo "$MEM_DESC" | grep -q "max_memory:"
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
wait_for_count envdemo 2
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
ALL_PIDS="$("$BIN" ls | awk '$3 ~ /^[0-9]+$/ { print $3 }' | sort -n -u)"
"$BIN" delete all
wait_all_deleted "$ALL_PIDS"
echo "single instance (name:id), all shortcut, delete-all absence, and worker exit verified"

echo "=== 26. built-in TCP reverse proxy (--proxy-port) ==="
PROXY_WORKER="$RUN_DIR/proxy_worker.py"
cat > "$PROXY_WORKER" <<'PY'
import http.server
import os

inst = os.environ.get("MOOND_INSTANCE_ID", "?")
port = int(os.environ.get("PORT", "0"))

class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = f"worker={inst} port={port}\n".encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass

http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
PY
PROXY_STARTED=0
for ((attempt = 1; attempt <= 3; attempt++)); do
  PROXY_PORT="$(pick_proxy_port)"
  PROXY_BASE_PORT="$((PROXY_PORT + 1))"
  if "$BIN" start --name proxyweb -i 2 --proxy-port "$PROXY_PORT" \
    --proxy-base-port "$PROXY_BASE_PORT" -- python3 "$PROXY_WORKER"; then
    PROXY_STARTED=1
    break
  fi
  sleep 0.2
done
[ "$PROXY_STARTED" -eq 1 ] || fail "could not bind an isolated proxy port after 3 attempts"
wait_for_status_count proxyweb online 2 >/dev/null
"$BIN" describe proxyweb | grep -q "tcp_proxy:"
ALL_PROXY_RESPS=""
for ((i = 0; i < 100; i++)); do
  RESP1=$(curl -fsS --max-time 2 "http://127.0.0.1:${PROXY_PORT}/" 2>/dev/null || true)
  RESP2=$(curl -fsS --max-time 2 "http://127.0.0.1:${PROXY_PORT}/" 2>/dev/null || true)
  ALL_PROXY_RESPS="${RESP1} ${RESP2}"
  if printf '%s' "$ALL_PROXY_RESPS" | grep -q "worker=0" &&
     printf '%s' "$ALL_PROXY_RESPS" | grep -q "worker=1"; then
    break
  fi
  sleep 0.2
done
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
"$BIN" start --name alertapp --max-restarts 1 --restart-delay 100 --alert-cmd "echo \$MOOND_EVENT:\$MOOND_APP_NAME > '$ALERT_OUT'" -- /bin/sh -c 'exit 1'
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
expect_fail "$BIN" init "$RUN_DIR/init-extra.json" "$RUN_DIR/init-extra-2.json"
expect_fail "$BIN" init --unknown-option
echo "moond init verified"

echo "=== 31. final kill ==="
"$BIN" kill
wait_daemon_stopped >/dev/null
"$BIN" ls || true

echo "=== ALL E2E TESTS PASSED ==="
