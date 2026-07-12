#!/usr/bin/env python3
"""
Patches the gralloc.gbm.so SIGFPE (divide-by-zero) bug affecting host GPU
mode on some custom AOSP-15 redroid builds. See gralloc-gbm-sigfpe.md for
the full writeup.

Usage: patch_gralloc.py <path-to-gralloc.gbm.so>

Idempotent: safe to run twice (checks the bytes before writing).
"""
import sys

OFFSET = 22482
OLD = b"\x31\xc9"  # xor %ecx,%ecx  -> ecx=0, divides by zero later
NEW = b"\xb1\x04"  # mov $0x4,%cl   -> ecx=4, matches the known-working build

def main():
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(1)
    path = sys.argv[1]
    with open(path, "r+b") as f:
        f.seek(OFFSET)
        current = f.read(2)
        if current == NEW:
            print("Already patched, nothing to do.")
            return
        if current != OLD:
            print(f"Unexpected bytes at offset {OFFSET}: {current.hex()} "
                  f"(expected {OLD.hex()}). Refusing to patch — this may not "
                  f"be the same gralloc.gbm.so build this patch targets.")
            sys.exit(1)
        f.seek(OFFSET)
        f.write(NEW)
    print(f"Patched {path}: offset {OFFSET} {OLD.hex()} -> {NEW.hex()}")

if __name__ == "__main__":
    main()
