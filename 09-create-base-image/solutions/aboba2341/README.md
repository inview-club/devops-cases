# Кейс №9 (Advanced) — Создание базового Docker-образа Astra Linux SE 1.8 с помощью Packer и Vagrant

Решение кейса [09-create-base-image](../../README-ru.md) на уровне **Advanced**.

Образ виртуальной машины **Astra Linux SE 1.8.7** полностью автоматически собирается с помощью **HashiCorp Packer** (QEMU + `cloud-init` `cidata` + post-processor `vagrant`) на базе официального cloud-init образа `qcow2` (~670 МБ). Затем **HashiCorp Vagrant** (`vagrant-qemu` на macOS Apple Silicon / `libvirt` на Linux KVM) поднимает ВМ из собранного бокса `astra18.box`, провижинер внутри ВМ собирает минимальную корневую ФС через `debootstrap` и упаковывает её в `astra-rootfs.tar`, а на хостовой ОС архив импортируется в Docker командой `docker import`.

---

## Окружение

| Компонент | Версия / параметры |
| :--- | :--- |
| Хост | macOS 26.5.1, Apple Silicon (`arm64`), 8 ГБ RAM |
| QEMU | `11.1.4` (`qemu-system-x86_64`, эмуляция `-accel tcg,thread=multi`) |
| Packer | `1.16.3` (плагины `hashicorp/qemu v1.1.8`, `hashicorp/vagrant v1.1.7`) |
| Vagrant | `2.4.9` + плагин `vagrant-qemu 0.8.0` |
| Docker | Docker Desktop `29.8.2` |
| Исходный образ | Официальный UBI cloud-init образ `alse-1.8.7-base-cloudinit-mg16.7.0-amd64.qcow2` (670 МБ) с [dl.astralinux.ru](https://dl.astralinux.ru/artifactory/mg-generic/alse/cloudinit/) |

---

## Структура решения

```text
aboba2341/
├── .gitignore
├── README.md
├── Vagrantfile                        # Конфигурация ВМ (провайдеры qemu и libvirt, synced folder, provisioner)
├── packer/
│   ├── astra.pkr.hcl                  # HCL2-шаблон Packer: cloud-init, provisioning, упаковка astra18.box
│   └── cloud-init/
│       ├── meta-data                  # Метаданные NoCloud (cidata)
│       └── user-data                  # Создание пользователя vagrant, SSH-ключ и passwordless sudo
└── scripts/
    └── build-rootfs.sh                # Сборка chroot через debootstrap, генерация локалей, упаковка tar
```

*(Тяжёлые бинарные артефакты `*.qcow2`, `*.box`, `*.tar`, `packer/images/`, `share/`, `.vagrant/` исключены через `.gitignore`.)*

---

## Воспроизведение по шагам

### 1. Установка инструментов (macOS Apple Silicon)

```bash
brew install qemu xorriso
# Packer 1.16.3 (или brew install hashicorp/tap/packer)
brew install --cask hashicorp/tap/hashicorp-vagrant
vagrant plugin install vagrant-qemu
```

### 2. Загрузка официального cloud-init образа Astra Linux SE 1.8.7

```bash
mkdir -p packer/images
curl -fSL -o packer/images/alse-1.8.7-base-cloudinit-mg16.7.0-amd64.qcow2 \
  https://dl.astralinux.ru/artifactory/mg-generic/alse/cloudinit/alse-1.8.7-base-cloudinit-mg16.7.0-amd64.qcow2
```

Контрольная сумма SHA256 (`fa4de2be6104f6e3080926dda2c3902696fcab84cbec70696f90eb32140917db`) проверяется самим Packer при сборке.

### 3. Сборка Vagrant-бокса в Packer

```bash
cd packer
packer init .
packer validate .
packer build .
```

В ходе сборки Packer:
1. Создаёт ISO `cidata` из `packer/cloud-init/{meta-data,user-data}` (пользователь `vagrant`, SSH-ключ, `sudo` без пароля).
2. Запускает ВМ в QEMU (`qemu-system-x86_64`, `-accel tcg,thread=multi`, `-vga std`), подключается по SSH и выполняет shell-provisioning:
   - настраивает статический DNS (`77.88.8.8`, `8.8.8.8`) и универсальный DHCP в `systemd-networkd` для любого имени интерфейса `en*`;
   - подключает официальный репозиторий `https://dl.astralinux.ru/astra/stable/1.8_x86-64/repository-main/`;
   - устанавливает `debootstrap`, `docker.io`, `rsync`, `ca-certificates` и добавляет `vagrant` в группу `docker`;
   - очищает кэш APT и отключает повторный запуск `cloud-init`.
3. Через post-processor `vagrant` собирает `astra18.box`.

Фрагмент реального вывода сборки:

```text
Build 'astra18.qemu.astra18' finished after 5 minutes 41 seconds.

==> Builds finished. The artifacts of successful builds are:
--> astra18.qemu.astra18: 'libvirt' provider box: astra18.box
```

*(На Linux x86_64 с KVM можно ускорить сборку, передав `packer build -var accel=kvm .`.)*

### 4. Запуск ВМ и сборка rootfs через Vagrant

```bash
cd ..
mkdir -p share
vagrant box add --force --name astra18 packer/astra18.box
vagrant up --provider=qemu
```

`vagrant up` поднимает ВМ из `astra18.box`, синхронизирует выделенную папку обмена `./share` → `/srv/share` через `rsync` (корневая папка проекта отключена, чтобы не копировать крупные артефакты Packer) и запускает провижинер `scripts/build-rootfs.sh`:
- собирает минимальный chroot `1.8_x86-64` (`--variant=minbase`) с пакетами `ncurses-term`, `nano`, `locales`, `ca-certificates`;
- прописывает официальный репозиторий в `/etc/apt/sources.list` внутри chroot;
- генерирует локали `ru_RU.UTF-8` и `en_US.UTF-8`;
- очищает кэш APT и упаковывает корневую ФС в `/home/vagrant/astra-rootfs.tar` (196 МБ).

Фрагмент вывода:

```text
default: I: Base system installed successfully.
default: ==> [2/5] Настройка репозитория APT внутри chroot...
default: ==> [3/5] Генерация локалей ru_RU.UTF-8 и en_US.UTF-8...
default: Generating locales (this might take a while)...
default:   en_US.UTF-8... done
default:   ru_RU.UTF-8... done
default: Generation complete.
default: ==> [4/5] Очистка кэша APT внутри chroot...
default: ==> [5/5] Упаковка корневой ФС в /home/vagrant/astra-rootfs.tar...
default: -rw-r--r-- 1 vagrant vagrant 196M дек 14 19:21 /home/vagrant/astra-rootfs.tar
default: 4188ea8530e882f00c490056a41cd925fddc2aee43e06ae9283bbfeb7b0f28c7  /home/vagrant/astra-rootfs.tar
```

### 5. Перенос архива на хост и импорт в Docker

```bash
vagrant ssh-config > .vagrant/ssh-config
scp -F .vagrant/ssh-config default:/home/vagrant/astra-rootfs.tar ./share/astra-rootfs.tar
shasum -a 256 ./share/astra-rootfs.tar
vagrant halt

docker import --platform linux/amd64 \
  --change 'CMD ["/bin/bash"]' \
  --change 'ENV LANG=ru_RU.UTF-8' \
  --change 'ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' \
  ./share/astra-rootfs.tar astra:1.8
```

---

## Проверка результата

```bash
$ docker images astra:1.8
IMAGE       ID             DISK USAGE   CONTENT SIZE
astra:1.8   327c8edc61f7   311MB        86.5MB

$ docker run --rm --platform linux/amd64 astra:1.8 bash -c '
  cat /etc/astra_version
  grep -E "^(PRETTY_NAME|VERSION_ID|VARIANT_ID)=" /etc/os-release
  uname -m
  locale -a
  nano --version | head -n 1
  apt --version
  apt-get update -qq && echo "APT REPO OK"
'
1.8.7
PRETTY_NAME="Astra Linux"
VERSION_ID=1.8_x86-64
VARIANT_ID=se
x86_64
C
C.utf8
en_US.utf8
POSIX
ru_RU.utf8
 GNU nano, версия 7.2
apt 2.6.1 (amd64)
APT REPO OK
```

## Особенности запуска на Apple Silicon (arm64)

1. **Эмуляция x86_64:** Astra Linux SE 1.8.7 публикуется под `amd64`, поэтому QEMU использует многопоточную программную эмуляцию (`-accel tcg,thread=multi`). Использование официального cloud-init образа `qcow2` (670 МБ) вместо 8-гигового установочного ISO сократило сборку бокса Packer до ~5.5 минут даже на MacBook с 8 ГБ RAM.
2. **Видеоадаптер в `vagrant-qemu`:** по умолчанию `vagrant-qemu` передаёт `-vga none`, из-за чего Astra Linux 1.8 может зависнуть при загрузке; добавление `-vga std` в `extra_qemu_args` решает проблему при сохранении headless-режима.
3. **DNS и имена сетевых интерфейсов:** встроенный DNS QEMU user-net (`10.0.2.3`) на macOS периодически не отвечает, поэтому в боксе прописаны статические DNS (`77.88.8.8`, `8.8.8.8`) и правило `systemd-networkd` для любого интерфейса `en*`.
4. **Платформа Docker:** при импорте и запуске на `arm64`-хосте используется `--platform linux/amd64`.
