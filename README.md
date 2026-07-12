# redroid15-gapps-arm64-fix

Patches and a build script to get a self-built [redroid](https://github.com/remote-android/redroid-doc)
Android 15 (x86_64) image doing three things no single pre-built image
combines out of the box:

- **Working ARM64→x86_64 translation** (`ndk_translation`), so ARM64-only
  apps/games actually run.
- **A real, working Google account login** (not just checkin/`android_id`
  generation — an actual `Add account` flow that completes).
- **Host-mode GPU acceleration** (not the CPU-bound software `guest` mode),
  without the `gralloc.gbm.so` SIGFPE crash some AOSP-15 builds hit.
- Optionally, **Magisk/root**, working with zero manual setup steps at boot.

## What this is *not*

This is **not** a ready-to-run Docker image, and it does **not** bundle,
mirror, or redistribute any Google Mobile Services / Play Store / Google
Play Services binaries. Those are Google's proprietary software. This repo
only contains:

- A patch to your own AOSP-15 redroid device tree (plain text, our own
  work, MIT-licensed — see `device-tree/`).
- A documented 2-byte binary patch for a Mesa `gralloc.gbm.so` bug (see
  `fixes/gralloc-gbm-sigfpe.md`) — the patch itself is just "flip these 2
  bytes", not a copy of anyone's binary.
- A script (`scripts/build.sh`) that *pulls the GApps components from their
  original public sources* (the `erstt` and `kylindemons` Docker Hub images
  — see Credits) and layers the patches on top, on your own machine. You end
  up with your own local image; nothing proprietary is ever committed to,
  or distributed from, this repository.

If you redistribute the *image* you build with this script, that's on you —
see the note in Legal below.

## Prerequisites

You need an AOSP-15 redroid build of your own, with `device-tree/redroid-prebuilts.patch`
applied to `device/redroid-prebuilts/`. Building AOSP from source is the
expensive part (~3-4 hours, needs a beefy swap tier — Soong's analysis phase
alone has been observed hitting ~25GB RAM) and is **not** automated by this
repo; follow the [redroid-doc](https://github.com/remote-android/redroid-doc)
build instructions with the standard `redroid_x86_64` device tree, apply the
patch here, and build normally. The output should be importable as a Docker
image (`system.img` + `vendor.img` → loop-mount → `tar --xattrs | docker import`).

Once you have that base image (referred to below as `redroid-jg-15:latest`,
name it whatever you like), everything else in this repo takes minutes, not
hours.

## Usage

```sh
# Base fixes: ARM64 translation + working login + host GPU
./scripts/build.sh redroid-jg-15:latest redroid-jg-15:v1.0

# Optionally, add Magisk root on top (do this LAST — see below)
./scripts/build.sh redroid-jg-15:v1.0 redroid-jg-15:v1.1 --with-magisk
```

Then boot normally:

```sh
docker run -itd --privileged --name my-redroid \
  -v my-redroid-data:/data \
  --device /dev/dri/renderD128 --device /dev/dri/card1 \
  redroid-jg-15:v1.0 \
  androidboot.redroid_width=600 androidboot.redroid_height=1000 \
  androidboot.redroid_gpu_mode=host
```

### Why patch order matters

Magisk's whole design is "never touch `/system`" — once it initializes, it
remounts `/system` read-only. If you want Magisk *and* the GMS/gralloc/ARM64
fixes, apply those first, commit, *then* layer Magisk on top of that image.
Doing it the other way round leaves you unable to write to `/system` at all
on the next boot.

### Why patching happens before first boot

Android's package manager caches package-scan results. Patching a
system-partition APK on a volume that's *already booted once* with the old
version often doesn't take effect even after a restart — the safe way is to
write the patched files in the few seconds after container creation, before
`sys.boot_completed` ever goes to `1` for the first time. `build.sh` does
this automatically.

## What's fixed, and how

| Problem | Fix | Details |
|---|---|---|
| ARM64 apps crash: `Couldn't load "/system/lib64/libberberis_exec_region.so"` | Add the missing companion library `libndk_translation.so` dlopens at runtime | `device-tree/redroid-prebuilts.patch` |
| `gpu_mode=host` crashes with SIGFPE in `gralloc.gbm.so` | 2-byte binary patch | `fixes/gralloc-gbm-sigfpe.md` |
| Settings won't open ("Device is not provisioned"), GMS/login broken | `settings put global device_provisioned 1` + `user_setup_complete 1` | Done at runtime in `build.sh` (lives in `/data`, per-instance) |
| Google sign-in WebView crashes on init (`ptrace`/cgroup denied in the container sandbox) | `--no-sandbox --single-process` WebView command-line flag | Done at runtime in `build.sh` (lives in `/data`, per-instance) |
| GMS/GSF signed with a community re-signing key, not Google's — self-updates fail signature checks, login broken | Swap `GmsCore.apk` + `GoogleServicesFramework.apk` + `Phonesky.apk` for a genuinely Google-signed trio | Sourced from the `kylindemons` image at build time, never bundled here |
| Magisk needs manual "tap OK, reboot" via its app on most prebuilt images | Bake the Magisk init triggers directly into `bootanim.rc` (root works from first boot, zero taps) | `fixes/bootanim.rc.magisk`, sourced from `erstt`'s own baked-in approach |

## Known limitation (not fixed, low priority)

Google Play Services will periodically try to self-update itself to a newer
build and fail with `INSTALL_FAILED_CONFLICTING_PROVIDER: ... com.google.settings
... already used by com.google.android.gsf`. This is a real, structural
mismatch between the GSF/GMS generations available from public sources —
attempts to swap in a newer coherent trio (from `erstt`, which ships GSF-15)
instead just moved the same conflict elsewhere (`com.google.android.gsf.gservices`),
because our SetupWizard/PartnerSetup packages (sourced from MindTheGapps)
expect the older provider-ownership scheme. It's a noisy background retry
loop, not a functional break — login and normal use aren't affected. If it
bothers you, disable auto-update for "Google Play services" from within the
Play Store app itself (per-app toggle, no ADB command needed).

## Credits

- [remote-android/redroid-doc](https://github.com/remote-android/redroid-doc) — the base project.
- [erstt](https://hub.docker.com/r/erstt/redroid) — source of the ARM64 guest runtime, the `gralloc.gbm.so` fix, and the Magisk baking approach.
- [kylindemons](https://hub.docker.com/r/kylindemons/redroid) — source of a genuinely Google-signed GMS/GSF/Vending trio.
- [MindTheGapps](https://gitlab.com/MindTheGapps/vendor_gapps) — GApps package used in the underlying AOSP build.

## Legal

This repository is MIT-licensed for the patches and scripts it contains.
It does not include, and `build.sh` does not embed, any Google proprietary
binaries — it only downloads them, at build time, from the same public
Docker Hub images the wider redroid/GApps community already uses and
distributes. What you do with the image you build locally is your own
call; this repo is documentation and tooling, not a distribution channel
for Google's software.
