#!/bin/bash
# Выполняется внутри ВМ Astra Linux 1.8 при запуске `vagrant up` / `vagrant provision`.
# Создаёт изолированное окружение chroot через debootstrap и упаковывает его в tar для `docker import`.
set -euo pipefail

SUITE="1.8_x86-64"
MIRROR="https://dl.astralinux.ru/astra/stable/1.8_x86-64/repository-main/"
CHROOT_DIR="/var/tmp/astra-chroot"
OUT_TAR="/home/vagrant/astra-rootfs.tar"

echo "==> [1/5] Сборка минимальной файловой системы Astra Linux (${SUITE}) через debootstrap..."
rm -rf "${CHROOT_DIR}"
debootstrap \
  --arch=amd64 \
  --variant=minbase \
  --components=main,contrib,non-free \
  --include=ncurses-term,nano,locales,ca-certificates \
  "${SUITE}" "${CHROOT_DIR}" "${MIRROR}"

echo "==> [2/5] Настройка репозитория APT внутри chroot..."
echo "deb ${MIRROR} ${SUITE} main contrib non-free" > "${CHROOT_DIR}/etc/apt/sources.list"

echo "==> [3/5] Генерация локалей ru_RU.UTF-8 и en_US.UTF-8..."
sed -i 's/^# *\(ru_RU.UTF-8\)/\1/; s/^# *\(en_US.UTF-8\)/\1/' "${CHROOT_DIR}/etc/locale.gen"
chroot "${CHROOT_DIR}" locale-gen

echo "==> [4/5] Очистка кэша APT внутри chroot..."
chroot "${CHROOT_DIR}" apt-get clean
rm -rf "${CHROOT_DIR}"/var/lib/apt/lists/*

echo "==> [5/5] Упаковка корневой ФС в ${OUT_TAR}..."
tar --numeric-owner -C "${CHROOT_DIR}" -cf "${OUT_TAR}" .
chown vagrant:vagrant "${OUT_TAR}"

if [ -d /srv/share ]; then
  cp "${OUT_TAR}" /srv/share/astra-rootfs.tar
fi

ls -lh "${OUT_TAR}"
sha256sum "${OUT_TAR}"
