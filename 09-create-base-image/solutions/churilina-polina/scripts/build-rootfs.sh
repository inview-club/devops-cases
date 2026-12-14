#!/bin/bash
# Выполняется внутри ВМ Astra Linux: собирает минимальную файловую систему Astra 1.8
# через debootstrap в chroot и упаковывает её в tar для docker import.
set -euo pipefail

SUITE=1.8_x86-64
MIRROR=https://dl.astralinux.ru/astra/stable/1.8_x86-64/repository-main/
ROOT=/var/tmp/astra-chroot
OUT=/home/vagrant/astra-rootfs.tar

rm -rf "$ROOT"
debootstrap --arch=amd64 --variant=minbase \
  --components=main,contrib,non-free \
  --include=ncurses-term,nano,locales,ca-certificates \
  "$SUITE" "$ROOT" "$MIRROR"

# Источник пакетов внутри образа, чтобы в контейнере работал apt
echo "deb $MIRROR $SUITE main contrib non-free" > "$ROOT/etc/apt/sources.list"

# Локали для русского и английского
sed -i 's/^# *\(ru_RU.UTF-8\)/\1/; s/^# *\(en_US.UTF-8\)/\1/' "$ROOT/etc/locale.gen"
chroot "$ROOT" locale-gen

# Кэш пакетов в образе не нужен
chroot "$ROOT" apt-get clean
rm -rf "$ROOT"/var/lib/apt/lists/*

tar --numeric-owner -C "$ROOT" -cf "$OUT" .
chown vagrant:vagrant "$OUT"
ls -lh "$OUT"
sha256sum "$OUT"
