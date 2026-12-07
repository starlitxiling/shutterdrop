#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONTAINER_NAME="${SHUTTERDROP_DEV_CONTAINER:-shutterdrop-dev-hot}"
VMSERVICE_PORT="${VMSERVICE_PORT:-38123}"
PID_FILE="/workspace/.flutter_dev.pid"
ADB_SOCKET="${ADB_SERVER_SOCKET:-tcp:host.docker.internal:5037}"

resolve_adb_serial() {
  local explicit="${1:-${ADB_SERIAL:-}}"
  adb start-server >/dev/null
  if [[ -n "$explicit" ]]; then
    local state
    state="$(adb devices | awk -v id="$explicit" '$1 == id { print $2; exit }')"
    if [[ "$state" != "device" ]]; then
      echo "ERROR: ADB device '$explicit' is not online (state='${state:-missing}')." >&2
      exit 1
    fi
    printf '%s\n' "$explicit"
    return 0
  fi

  local first_online
  first_online="$(adb devices | awk 'NR>1 && $2 == "device" { print $1; exit }')"
  if [[ -z "$first_online" ]]; then
    echo "ERROR: No online Android device found in 'adb devices'. Connect/unlock the phone and retry." >&2
    exit 1
  fi
  printf '%s\n' "$first_online"
}

cmd_run() {
  local serial
  serial="$(resolve_adb_serial "${1:-}")"
  docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true

  echo "==> Starting Flutter Debug Hot Reload session on device: $serial"
  echo "    Container : $CONTAINER_NAME"
  echo "    VMService : dynamic adb forward watcher -> $ADB_SOCKET"
  echo "    Shortcuts : 'make dev-reload' (1s), 'make dev-restart' (~1.5s), 'make dev-stop'"

  exec docker compose -f docker-compose.yml run --rm \
    --name "$CONTAINER_NAME" \
    -e ADB_SERVER_SOCKET="$ADB_SOCKET" \
    -e VMSERVICE_PORT="$VMSERVICE_PORT" \
    -e ADB_SERIAL="$serial" \
    -e PID_FILE="$PID_FILE" \
    dev bash -lc '
      set -euo pipefail
      mkdir -p "${ANDROID_USER_HOME:-/cache/gradle/.android}"
      rm -f "$PID_FILE"
      python3 - "$ADB_SERIAL" <<'\''PYEOF'\'' &
import os
import re
import socket
import subprocess
import sys
import threading
import time

serial = sys.argv[1]
target_host = os.environ.get("VMSERVICE_TARGET_HOST", "host.docker.internal")
line_re = re.compile(r"^(\S+)\s+tcp:(\d+)\s+tcp:(\d+)\s*$")

active_servers = {}

def pipe(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError as exc:
        print(f"[vmservice-relay] stream closed: {exc}", file=sys.stderr)
    finally:
        for sock in (src, dst):
            try:
                sock.close()
            except OSError as exc:
                print(f"[vmservice-relay] socket close error: {exc}", file=sys.stderr)

def serve_forward(host_port):
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.settimeout(0.5)
    try:
        srv.bind(("127.0.0.1", host_port))
        srv.listen(32)
    except OSError as exc:
        print(f"[vmservice-relay] failed to bind 127.0.0.1:{host_port}: {exc}", file=sys.stderr, flush=True)
        srv.close()
        active_servers.pop(host_port, None)
        return
    print(f"[vmservice-relay] proxying 127.0.0.1:{host_port} -> {target_host}:{host_port}", file=sys.stderr, flush=True)
    stop_event = active_servers[host_port]["stop"]
    try:
        while not stop_event.is_set():
            try:
                client, _ = srv.accept()
            except TimeoutError:
                continue
            except OSError as exc:
                if not stop_event.is_set():
                    print(f"[vmservice-relay] accept error on {host_port}: {exc}", file=sys.stderr)
                break
            try:
                upstream = socket.create_connection((target_host, host_port), timeout=5)
                upstream.settimeout(None)
            except OSError as exc:
                print(f"[vmservice-relay] upstream {target_host}:{host_port} unavailable: {exc}", file=sys.stderr)
                try:
                    client.close()
                except OSError as close_exc:
                    print(f"[vmservice-relay] client close error: {close_exc}", file=sys.stderr)
                continue
            threading.Thread(target=pipe, args=(client, upstream), daemon=True).start()
            threading.Thread(target=pipe, args=(upstream, client), daemon=True).start()
    finally:
        try:
            srv.close()
        except OSError as exc:
            print(f"[vmservice-relay] listener close error: {exc}", file=sys.stderr)

while True:
    try:
        out = subprocess.check_output(
            ["adb", "-s", serial, "forward", "--list"],
            text=True,
            stderr=subprocess.STDOUT,
            timeout=3,
        )
        wanted_ports = set()
        for line in out.splitlines():
            m = line_re.match(line.strip())
            if m and m.group(1) == serial:
                wanted_ports.add(int(m.group(2)))
        for p in list(active_servers.keys()):
            if p not in wanted_ports:
                entry = active_servers.pop(p)
                entry["stop"].set()
        for p in wanted_ports:
            if p not in active_servers:
                stop_ev = threading.Event()
                t = threading.Thread(target=serve_forward, args=(p,), daemon=True)
                active_servers[p] = {"stop": stop_ev, "thread": t}
                t.start()
    except (subprocess.SubprocessError, OSError) as exc:
        print(f"[vmservice-relay] forward poll failed: {exc}", file=sys.stderr)
    time.sleep(0.15)
PYEOF
      RELAY_PID=$!
      cleanup() {
        kill "$RELAY_PID" 2>/dev/null || true
        rm -f "$PID_FILE"
      }
      trap cleanup EXIT INT TERM

      cd /workspace/app
      flutter pub get
      flutter run -d "$ADB_SERIAL" --debug --host-vmservice-port="$VMSERVICE_PORT" --pid-file="$PID_FILE"
    '
}

cmd_signal() {
  local sig="$1"
  local label="$2"
  docker exec "$CONTAINER_NAME" sh -lc "
    if [ ! -s '$PID_FILE' ]; then
      echo 'ERROR: No active Flutter PID file at $PID_FILE inside $CONTAINER_NAME.' >&2
      exit 1
    fi
    pid=\$(cat '$PID_FILE')
    kill -$sig \"\$pid\"
    echo 'Sent $sig ($label) to Flutter PID '\"\$pid\"' inside $CONTAINER_NAME.'
  "
}

cmd_install() {
  local serial
  serial="$(resolve_adb_serial "${1:-}")"
  make build-apk
  adb -s "$serial" install -r app/build/app/outputs/flutter-apk/app-debug.apk
}

cmd_stop() {
  docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
  rm -f "$ROOT_DIR/.flutter_dev.pid"
  echo "Stopped Flutter hot-reload container '$CONTAINER_NAME'."
}

subcmd="${1:-run}"
case "$subcmd" in
  run)
    shift || true
    cmd_run "${1:-}"
    ;;
  reload)
    cmd_signal USR1 "hot reload"
    ;;
  restart)
    cmd_signal USR2 "hot restart"
    ;;
  install)
    shift || true
    cmd_install "${1:-}"
    ;;
  stop)
    cmd_stop
    ;;
  *)
    # Treat unknown single arg as an ADB serial for `run`.
    cmd_run "$subcmd"
    ;;
esac
