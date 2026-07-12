# gralloc.gbm.so SIGFPE on `gpu_mode=host`

## Symptom

On a custom AOSP-15 redroid build, `androidboot.redroid_gpu_mode=host` crashes
immediately: `android.hardware.graphics.allocator@2.0-service` dies with
`SIGFPE` (divide-by-zero) as soon as anything asks it to allocate a GPU
buffer. `gpu_mode=guest` (software rendering) works, but is CPU-bound and
much slower.

## Root cause

Found by diffing `/vendor/lib64/hw/gralloc.gbm.so` (49792 bytes both sides)
between a broken build and a known-working one (same file size, different
hash — only 2 bytes differ). Disassembly with `objdump -d` around the diff
offset shows, inside `gralloc_gbm_bo_create`:

```asm
; broken build
67d2: xor %ecx,%ecx      ; ecx = 0
...
67db: xor %edx,%edx
67dd: div %ecx           ; divide by zero -> SIGFPE

; working build
67d2: mov $0x4,%cl       ; ecx = 4
```

One branch of a bytes-per-pixel computation resolves to 0 for a buffer
format this particular Mesa build doesn't handle, and the result feeds
straight into a `div` a few instructions later. The working build hardcodes
4 (bytes per pixel for a 32-bit RGBA-ish format) on that branch instead.

## Fix

Two-byte binary patch, file offset 22482 (0-indexed):

| offset | before | after |
|---|---|---|
| 22482–22483 | `31 C9` (`xor %ecx,%ecx`) | `B1 04` (`mov $0x4,%cl`) |

`patch_gralloc.py` in this directory applies it and is idempotent (checks
the bytes before writing, no-ops if already patched).

```sh
python3 patch_gralloc.py /path/to/gralloc.gbm.so
```

This only matters if your build's `gralloc.gbm.so` is bit-identical (or at
least offset-identical) to the one this was found on. If the offset check
fails, your Mesa build differs and you'll need to find the equivalent branch
yourself (search for a `div`/`idiv` a few instructions after a suspicious
`xor %reg,%reg` inside `gralloc_gbm_bo_create`).
