#!/bin/bash
# Достаёт ядро и initrd установщика из ISO. Графическое меню загрузчика Astra
# зависает под эмуляцией x86 (QEMU tcg), поэтому Packer загружает установщик
# напрямую: qemu -kernel/-initrd/-append.
set -euo pipefail
ISO=${1:-packer/iso/installation-1.8.7.65-27.10.2026_12.17-di.iso}
OUT=$(dirname "$ISO")
xorriso -osirrox on -indev "$ISO" \
  -extract /install.amd/vmlinuz "$OUT/vmlinuz" \
  -extract /install.amd/initrd.gz "$OUT/initrd.gz"
chmod u+w "$OUT/vmlinuz" "$OUT/initrd.gz"
ls -lh "$OUT/vmlinuz" "$OUT/initrd.gz"
