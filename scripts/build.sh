#!/bin/bash
# Layers the ARM64 + GApps-login + host-GPU + (optionally) Magisk fixes on top
# of an already-built redroid-15 AOSP image. See ../README.md for the full
# writeup and prerequisites.
#
# Usage:
#   ./build.sh <base-image> <output-tag> [--with-magisk]
#
# Example:
#   ./build.sh redroid-jg-15:latest redroid-jg-15:v1.0
#   ./build.sh redroid-jg-15:v1.0   redroid-jg-15:v1.1 --with-magisk
#
# IMPORTANT: patch everything BEFORE the container's first Android boot
# completes. Android's package manager caches package-scan results; patching
# files on an already-booted volume often silently keeps the old version
# active even after a restart. Also: once Magisk initializes, it remounts
# /system read-only (systemless philosophy) — always do the GMS/gralloc/ARM64
# layer FIRST, Magisk LAST.

set -euo pipefail

BASE_IMAGE="${1:?usage: build.sh <base-image> <output-tag> [--with-magisk]}"
OUTPUT_TAG="${2:?usage: build.sh <base-image> <output-tag> [--with-magisk]}"
WITH_MAGISK="${3:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ERSTT_IMG="erstt/redroid:15.0.0_ndk_magisk_litegapps_AVD"
KYLIN_IMG="kylindemons/redroid:15.0.0_amd64-GApps-Magisk-latest"

CNAME="redroid-build-$$"
VNAME="redroid-build-data-$$"

cleanup() {
  docker rm -f "$CNAME" >/dev/null 2>&1 || true
  docker volume rm "$VNAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "==> Pulling reference images (public, unmodified — never redistributed by this repo)"
docker pull "$ERSTT_IMG"
docker pull "$KYLIN_IMG"

echo "==> Extracting GMS/GSF/Vending trio from $KYLIN_IMG (real Google-signed)"
kcid=$(docker create "$KYLIN_IMG")
docker cp "$kcid:/system/product/priv-app/GmsCore/GmsCore.apk" "$WORK/GmsCore.apk"
docker cp "$kcid:/system/system_ext/priv-app/GoogleServicesFramework/GoogleServicesFramework.apk" "$WORK/GoogleServicesFramework.apk"
docker cp "$kcid:/system/product/priv-app/Phonesky/Phonesky.apk" "$WORK/Phonesky.apk"
docker rm -f "$kcid" >/dev/null

echo "==> Extracting gralloc.gbm.so + Magisk binaries from $ERSTT_IMG"
ecid=$(docker create "$ERSTT_IMG")
docker cp "$ecid:/vendor/lib64/hw/gralloc.gbm.so" "$WORK/gralloc.gbm.so"
if [ "$WITH_MAGISK" = "--with-magisk" ]; then
  for f in busybox magisk.apk magisk64 magiskboot magiskinit magiskpolicy; do
    docker cp "$ecid:/system/etc/init/magisk/$f" "$WORK/$f"
  done
fi
docker rm -f "$ecid" >/dev/null

echo "==> Patching gralloc.gbm.so (SIGFPE fix, see fixes/gralloc-gbm-sigfpe.md)"
python3 "$SCRIPT_DIR/../fixes/patch_gralloc.py" "$WORK/gralloc.gbm.so"

echo "==> Starting build container from $BASE_IMAGE"
docker volume create "$VNAME" >/dev/null
docker run -itd --privileged --name "$CNAME" \
  -v "$VNAME:/data" \
  "$BASE_IMAGE" \
  androidboot.redroid_gpu_mode=host >/dev/null

echo "==> Patching /system BEFORE first boot completes (packages.xml caching gotcha — see README)"
sleep 1
docker cp "$WORK/GmsCore.apk"                  "$CNAME:/system/product/priv-app/GmsCore/GmsCore.apk"
docker cp "$WORK/GoogleServicesFramework.apk"  "$CNAME:/system/system_ext/priv-app/GoogleServicesFramework/GoogleServicesFramework.apk"
docker cp "$WORK/Phonesky.apk"                 "$CNAME:/system/product/priv-app/Phonesky/Phonesky.apk"
docker cp "$WORK/gralloc.gbm.so"               "$CNAME:/vendor/lib64/hw/gralloc.gbm.so"
docker exec "$CNAME" sh -c '
  chmod 644 /system/product/priv-app/GmsCore/GmsCore.apk \
            /system/system_ext/priv-app/GoogleServicesFramework/GoogleServicesFramework.apk \
            /system/product/priv-app/Phonesky/Phonesky.apk \
            /vendor/lib64/hw/gralloc.gbm.so
'

echo "==> Waiting for boot"
for i in $(seq 1 30); do
  bc=$(docker exec "$CNAME" getprop sys.boot_completed 2>/dev/null || true)
  [ "$bc" = "1" ] && break
  sleep 2
done

echo "==> Applying runtime fixes (provisioning + WebView single-process)"
docker exec "$CNAME" sh -c '
  export PATH=/system/bin:$PATH
  settings put global device_provisioned 1
  settings put secure user_setup_complete 1
  echo "_ --no-sandbox --single-process --disable-features=WebViewSandboxedRenderer" > /data/local/tmp/webview-command-line
  chmod 0644 /data/local/tmp/webview-command-line
'

if [ "$WITH_MAGISK" = "--with-magisk" ]; then
  echo "==> Installing Magisk (baked-in, root works with zero manual steps)"
  docker exec "$CNAME" sh -c 'mkdir -p /system/etc/init/magisk'
  for f in busybox magisk.apk magisk64 magiskboot magiskinit magiskpolicy; do
    docker cp "$WORK/$f" "$CNAME:/system/etc/init/magisk/$f"
  done
  docker exec "$CNAME" sh -c '
    chmod 755 /system/etc/init/magisk/busybox /system/etc/init/magisk/magisk64 \
              /system/etc/init/magisk/magiskboot /system/etc/init/magisk/magiskinit \
              /system/etc/init/magisk/magiskpolicy
    chmod 644 /system/etc/init/magisk/magisk.apk
  '
  docker cp "$SCRIPT_DIR/../fixes/bootanim.rc.magisk" "$CNAME:/system/etc/init/bootanim.rc"
  docker exec "$CNAME" sh -c 'chmod 644 /system/etc/init/bootanim.rc'
  echo "==> Restarting to activate Magisk (this remounts /system read-only afterwards!)"
  docker restart "$CNAME" >/dev/null
  for i in $(seq 1 30); do
    bc=$(docker exec "$CNAME" getprop sys.boot_completed 2>/dev/null || true)
    [ "$bc" = "1" ] && break
    sleep 2
  done
fi

echo "==> Committing $OUTPUT_TAG"
docker commit "$CNAME" "$OUTPUT_TAG"
echo "==> Done. Boot a fresh container from $OUTPUT_TAG to verify (root ':/data' volume, don't reuse this build container's volume)."
