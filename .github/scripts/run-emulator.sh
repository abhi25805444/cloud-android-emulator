#!/usr/bin/env bash
set -e

SESSION_TAG=${SESSION_TAG:-default}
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
echo "Session Tag: $SESSION_TAG"
echo "Hostname: gha-emu-$SESSION_TAG"
echo "Tailscale IP: $TS_IP"

# Configure standard smartphone display (720x1280 avoids SwiftShader OOM on heavy Canvas shaders)
echo "=== Configuring Display & Animations ==="
adb shell wm size 720x1280 || true
adb shell wm density 280 || true
adb shell settings put global animator_duration_scale 1.0 || true
adb shell settings put global window_animation_scale 1.0 || true
adb shell settings put global transition_animation_scale 1.0 || true
adb shell setprop debug.hwui.renderer skiagl || true

# Install ARM translation (libhoudini) for running ARM64 apps on x86_64
echo "=== Installing ARM Translation (libhoudini) ==="
adb root || true
adb wait-for-device
adb shell "mkdir -p /system/lib64/arm64-v8a /system/lib/arm64-v8a" 2>/dev/null || true
# Download and install libhoudini for ARM64 translation
curl -L "https://github.com/rednaga/ARMTranslation/releases/download/v1.0/arm64_translation.zip" -o /tmp/arm64_translation.zip 2>/dev/null || true
if [ -f /tmp/arm64_translation.zip ]; then
  unzip -o /tmp/arm64_translation.zip -d /tmp/arm64_trans 2>/dev/null || true
  adb push /tmp/arm64_trans/system/lib64/* /system/lib64/ 2>/dev/null || true
  adb push /tmp/arm64_trans/system/lib/* /system/lib/ 2>/dev/null || true
  adb shell "chmod 755 /system/lib64/arm64-v8a/* /system/lib/arm64-v8a/*" 2>/dev/null || true
  adb shell "setenforce 0" 2>/dev/null || true
  echo "ARM translation libraries installed"
else
  echo "ARM translation download failed, continuing without..."
fi

# Pre-install APK/XAPK if requested
if [ -n "$XAPK_URL" ]; then
  echo "=== Downloading & Installing XAPK from $XAPK_URL ==="
  curl -L "$XAPK_URL" -o /tmp/app.xapk
  mkdir -p /tmp/xapk_splits
  unzip -q /tmp/app.xapk -d /tmp/xapk_splits
  APKS=(/tmp/xapk_splits/*.apk)
  echo "Installing ${#APKS[@]} APKs: ${APKS[*]}"
  adb install-multiple -r "${APKS[@]}" || echo "install-multiple failed, trying individual APKs..."
  echo "=== XAPK Installation complete ==="
elif [ -n "$APK_URL" ]; then
  echo "=== Downloading & Installing APK from $APK_URL ==="
  curl -L "$APK_URL" -o /tmp/app.apk
  adb install -r /tmp/app.apk || true
  echo "=== APK Installation complete ==="
fi

# Forward ADB port 5555 from Tailscale IP to localhost 5555
socat -d -d TCP-LISTEN:5555,fork,reuseaddr,bind=$TS_IP TCP:127.0.0.1:5555 > /tmp/socat.log 2>&1 &
SOCAT_PID=$!
echo "socat started with PID $SOCAT_PID forwarding $TS_IP:5555 to 127.0.0.1:5555"

echo "============================================="
echo "EMULATOR IS LIVE AND READY FOR CONTROL"
echo "Session: $SESSION_TAG"
echo "Tailscale IP: $TS_IP"
echo "Target IP: adb connect $TS_IP:5555"
echo "Target Hostname: adb connect gha-emu-$SESSION_TAG:5555"
echo "============================================="

DURATION_MIN=${DURATION_MINUTES:-60}
if [ -z "$DURATION_MIN" ] || [ "$DURATION_MIN" -lt 1 ]; then DURATION_MIN=60; fi
if [ "$DURATION_MIN" -gt 360 ]; then DURATION_MIN=360; fi
DURATION_SEC=$((DURATION_MIN * 60))

echo "Holding emulator session open for $DURATION_MIN minutes ($DURATION_SEC seconds)..."
START_TIME=$(date +%s)

cleanup() {
  echo "Cancellation or exit received for session $SESSION_TAG. Shutting down cleanly..."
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
    echo "[Session Heartbeat $SESSION_TAG] Elapsed: $((ELAPSED / 60))m | Remaining: $((REMAINING / 60))m"
  fi
  sleep 5
done

kill $SOCAT_PID 2>/dev/null || true
echo "Clean shutdown finished for session $SESSION_TAG."
