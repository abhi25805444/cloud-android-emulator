#!/usr/bin/env bash
set -e

echo "=== Test 1: Verifying KVM & Boot ==="
test -e /dev/kvm && echo "KVM is available at /dev/kvm" || echo "WARNING: /dev/kvm missing"
adb wait-for-device
BOOT_COMPLETED=$(adb shell getprop sys.boot_completed | tr -d '\r')
echo "sys.boot_completed=$BOOT_COMPLETED"

echo "=== Pre-authorizing ADB client key ==="
if [ -n "$ADB_PUBLIC_KEY" ]; then
  adb root || true
  adb wait-for-device
  echo "$ADB_PUBLIC_KEY" | adb shell 'mkdir -p /data/misc/adb && cat >> /data/misc/adb/adb_keys && chown system:shell /data/misc/adb/adb_keys 2>/dev/null && chmod 640 /data/misc/adb/adb_keys 2>/dev/null' || true
  adb shell setprop ro.adb.secure 0 || true
fi

echo "=== Listening Ports Pre-Forwarding ==="
sudo netstat -tlpn || sudo ss -tlpn || true

echo "=== Setting up Tailscale ADB Forwarding ==="
TS_IP=$(tailscale ip -4)
echo "Tailscale IP: $TS_IP"

# Forward ADB port 5555 from Tailscale IP to localhost 5555
socat -d -d TCP-LISTEN:5555,fork,reuseaddr,bind=$TS_IP TCP:127.0.0.1:5555 > /tmp/socat.log 2>&1 &
SOCAT_PID=$!
echo "socat started with PID $SOCAT_PID forwarding $TS_IP:5555 to 127.0.0.1:5555"

echo "============================================="
echo "EMULATOR IS LIVE AND READY FOR CONTROL"
echo "Tailscale IP: $TS_IP"
echo "Target: adb connect $TS_IP:5555"
echo "============================================="

DURATION_MIN=${DURATION_MINUTES:-60}
if [ -z "$DURATION_MIN" ] || [ "$DURATION_MIN" -lt 1 ]; then DURATION_MIN=60; fi
if [ "$DURATION_MIN" -gt 360 ]; then DURATION_MIN=360; fi
DURATION_SEC=$((DURATION_MIN * 60))

echo "Holding emulator session open for $DURATION_MIN minutes ($DURATION_SEC seconds)..."
START_TIME=$(date +%s)

cleanup() {
  echo "Cancellation or exit received. Shutting down cleanly..."
  kill $SOCAT_PID 2>/dev/null || true
  exit 0
}

trap cleanup SIGINT SIGTERM

while true; do
  NOW=$(date +%s)
  ELAPSED=$((NOW - START_TIME))
  if [ $ELAPSED -ge $DURATION_SEC ]; then
    echo "Duration limit reached ($DURATION_SEC s). Exiting."
    break
  fi
  REMAINING=$((DURATION_SEC - ELAPSED))
  if [ $((ELAPSED % 60)) -eq 0 ]; then
    echo "[Session Heartbeat] Elapsed: $((ELAPSED / 60))m | Remaining: $((REMAINING / 60))m"
  fi
  sleep 5
done

kill $SOCAT_PID 2>/dev/null || true
echo "Clean shutdown finished."
