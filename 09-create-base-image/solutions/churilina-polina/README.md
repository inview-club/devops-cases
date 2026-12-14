# Кейс 09, Advanced: Docker-образ Astra Linux через Packer и Vagrant

Выполнила: Полина Чурилина

Образ виртуальной машины Astra Linux SE 1.8 собирает **Packer** с официального установочного ISO, полностью автоматически. ВМ из этого образа поднимает **Vagrant**. Внутри ВМ `debootstrap` разворачивает минимальную Astra в chroot, а `tar` упаковывает её. На хосте архив превращается в Docker-образ через `docker import`.

Особенность моего решения: всё собрано на **MacBook с Apple Silicon (arm64)**, а Astra Linux существует только для x86_64. Поэтому ВМ работает под программной эмуляцией QEMU (TCG), без аппаратного ускорения. Отсюда большинство граблей ниже.

## Результат

```
$ docker images astra
IMAGE       ID             DISK USAGE   CONTENT SIZE
astra:1.8   00359699cbe0        311MB         86.5MB

$ docker run --rm --platform linux/amd64 astra:1.8 bash -c 'cat /etc/astra_version; uname -m; apt --version'
1.8.7
x86_64
apt 2.6.1 (amd64)
```

В образе есть командная оболочка, локали `ru_RU.UTF-8` и `en_US.UTF-8`, `nano` и `ncurses-term`. Внутри работает `apt`: из контейнера ставятся пакеты из репозитория Astra.

## Структура

```
churilina-polina/
├── README.md
├── .gitignore                   # ISO, диски, боксы и tar в репозиторий не попадают
├── Vagrantfile                  # ВМ из бокса astra18, провайдер vagrant-qemu
├── packer/
│   ├── astra.pkr.hcl            # два этапа: install (установка с ISO) и box (provisioning + Vagrant-бокс)
│   └── http/
│       ├── preseed.cfg          # ответы debian-installer для Astra 1.8
│       └── vagrant.pub          # публичный ключ Vagrant (стандартный insecure key)
├── images/                     # скриншоты выполнения
└── scripts/
    ├── extract-installer.sh     # достаёт ядро и initrd установщика из ISO
    └── build-rootfs.sh          # debootstrap + tar, выполняется внутри ВМ
```

## Окружение

| Что | Версия |
|---|---|
| Хост | MacBook Air, Apple Silicon (arm64), macOS 26, 24 ГБ RAM |
| QEMU | 11.1 (`qemu-system-x86_64`, ускоритель `tcg,thread=multi`) |
| Packer | 1.16.3, плагины `hashicorp/qemu` 1.1.8 и `hashicorp/vagrant` 1.1.7 |
| Vagrant | 2.4.9 + плагин `vagrant-qemu` 0.8.0 |
| Docker | Docker Desktop 29.7 |
| Образ ОС | `installation-1.8.7.65-27.10.2026_12.17-di.iso`, 7.6 ГБ, с [dl.astralinux.ru](https://dl.astralinux.ru/astra/stable/1.8_x86-64/iso/) |

В условии кейса ISO предлагается только для 1.7, потому что обычный ISO 1.8 использует новый установщик `astra-installer` с собственным форматом ответов. Для 1.8 Astra публикует отдельный образ с классическим `debian-installer` (`-di.iso`). Я взяла его: так используется актуальная версия 1.8, а установку можно полностью автоматизировать обычным preseed, как Debian. Готовый `.ova` 1.8 не понадобился, система ставится с нуля.

## Как воспроизвести

### 0. Инструменты

```bash
brew install qemu xorriso hashicorp/tap/packer
brew install --cask hashicorp/tap/hashicorp-vagrant
vagrant plugin install vagrant-qemu
```

### 1. Образ ISO

```bash
mkdir -p packer/iso
curl -o packer/iso/installation-1.8.7.65-27.10.2026_12.17-di.iso \
  https://dl.astralinux.ru/astra/stable/1.8_x86-64/iso/installation-1.8.7.65-27.10.2026_12.17-di.iso
./scripts/extract-installer.sh
```

Контрольная сумма образа зашита в `astra.pkr.hcl`, Packer проверяет её сам.

### 2. Packer: установка (этап `install`)

```bash
cd packer
packer init .
packer build -only='install.*' .
```

QEMU загружает ядро установщика напрямую (`-kernel`/`-initrd`), а параметры автоустановки передаются через `-append`. Установщик берёт `preseed.cfg` со встроенного HTTP-сервера Packer, ставит минимальную систему с SSH и выключает ВМ. Под эмуляцией этот этап занимает **около 30 минут**, если у Mac есть свободная память. Когда параллельно работали другие ВМ и Docker и macOS ушла в своп, тот же этап шёл несколько часов. Дольше всего собирается initramfs. Результат: `output-install/astra18-installed.qcow2`.

### 3. Packer: Vagrant-бокс (этап `box`)

```bash
packer build -only='box.*' .
```

Packer загружает установленную систему, подключается по SSH и выполняет provisioning:
- кладёт ключ Vagrant;
- настраивает сеть и DNS (см. грабли 6 и 7);
- подключает сетевой репозиторий Astra и ставит `docker.io` и `debootstrap`.

После этого ВМ выключается, а post-processor `vagrant` упаковывает диск в `astra18.box` (провайдер `libvirt`, архитектура `amd64`). Этап занимает около 3 минут.

### 4. Vagrant: ВМ и сборка rootfs

```bash
cd ..
vagrant box add --name astra18 packer/astra18.box
vagrant up --provider=qemu
```

`vagrant up` создаёт ВМ из бокса и запускает провижинер `scripts/build-rootfs.sh`. Он вызывает `debootstrap --variant=minbase` для дистрибутива `1.8_x86-64` из официального репозитория, добавляет `ncurses-term`, `nano`, `locales` и `ca-certificates`, генерирует локали, чистит кэш apt и упаковывает chroot в `/home/vagrant/astra-rootfs.tar` (196 МБ).

Повторить только сборку rootfs на уже поднятой ВМ:

```bash
vagrant provision
```

### 5. Docker-образ на хосте

```bash
vagrant ssh-config > .vagrant/ssh-config
scp -F .vagrant/ssh-config default:/home/vagrant/astra-rootfs.tar .
shasum -a 256 astra-rootfs.tar   # совпадает с суммой, которую скрипт вывел внутри ВМ

docker import --platform linux/amd64 \
  --change 'CMD ["/bin/bash"]' \
  --change 'ENV LANG=ru_RU.UTF-8' \
  --change 'ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' \
  astra-rootfs.tar astra:1.8

docker run --rm -it --platform linux/amd64 astra:1.8
```

Образ собран под x86_64, поэтому на Mac с Apple Silicon Docker Desktop запускает его через эмуляцию. Флаг `--platform linux/amd64` нужен, чтобы Docker не искал arm64-вариант.

На Linux-хосте с KVM всё то же самое запускается заметно быстрее: в `astra.pkr.hcl` нужно передать `-var accel=kvm`, а в `Vagrantfile` использовать `vagrant-libvirt`.

## Ход выполнения

Все скриншоты сняты с одного прогона с нуля на моём Mac.

Версии инструментов:

![версии](images/01-versions.jpg)

**Packer, этап `install`.** Автоматическая установка с ISO заняла 31 минуту, ни одного вопроса установщик не задал:

![packer install](images/02-packer-install.jpg)

**Packer, этап `box`.** SSH, настройка сети и DNS, установка `docker.io` и `debootstrap`:

![packer box provisioning](images/03-packer-box-provision.jpg)

Упаковка в Vagrant-бокс `astra18.box`:

![packer box](images/04-packer-box-end.jpg)

**Vagrant.** Бокс добавлен, ВМ загрузилась, Vagrant заменил ключ и запустил провижинер с debootstrap:

![vagrant up](images/05-vagrant-up.jpg)

debootstrap завершён, локали сгенерированы, архив упакован, внутри ВМ посчитана sha256:

![debootstrap](images/06-debootstrap-end.jpg)

**Архив на хосте.** Контрольная сумма совпадает с посчитанной в ВМ:

![scp](images/07-copy-tar.jpg)

**Docker.** Импорт и запуск контейнера:

![docker import](images/08-docker-import.jpg)

![docker run](images/09-docker-run.jpg)

## Грабли

1. **Графическое меню загрузчика Astra зависает под эмуляцией.** Сначала Packer пытался «нажимать клавиши» в загрузочном меню, но под TCG оно замирает: таймер стоит на «0 s», клавиши не доходят ни через VNC, ни через монитор QEMU. Смена видеокарты не помогла. Решение: обойти меню. Ядро и initrd установщика извлекаются из ISO (`extract-installer.sh`) и передаются QEMU через `-kernel`/`-initrd`/`-append`. Из-за этого установка выделена в отдельный этап Packer: после неё ВМ выключается, а не перезагружается, иначе QEMU снова загрузил бы установщик.
2. **Лицензия спрашивается до загрузки preseed.** Пришлось передать `astra-license/license=true` прямо в параметрах ядра.
3. **Пароль не короче 8 символов.** Astra не принимает стандартный пароль `vagrant`, поэтому у пользователя `vagrant` пароль `vagrant123`. Вход в Vagrant идёт по ключу, так что на работу с Vagrant это не влияет.
4. **Бесконечный поиск драйверов.** Установщик перебирал устройства в поисках «недостающих прошивок» (`check-missing-firmware`, `mountmedia`). Под эмуляцией это растянулось на часы. Лечится одним ответом: `hw-detect/load_firmware=false`.
5. **Пароль GRUB.** Astra спрашивает пароль на редактирование меню загрузки. Ответ добавлен в preseed (`grub-installer/password`).
6. **DNS QEMU на macOS не отвечает.** Внутри ВМ `apt` не мог разрешить `dl.astralinux.ru`, хотя сеть была. Встроенный DNS user-net QEMU (`10.0.2.3`) на этом Mac молчит, а публичные DNS доступны. В боксе DNS прописан статически: Яндекс DNS и Google.
7. **Имя сетевого интерфейса.** Установщик привязал DHCP к `ens3`. В боксе сеть настраивает `systemd-networkd` для любого интерфейса `en*`, так что она не зависит от слота PCI.
8. **Vagrant запускает ВМ без видеокарты.** `vagrant-qemu` добавляет `-vga none`, и Astra без видеоадаптера не догружается: `vagrant up` полчаса ждал SSH. Та же ВМ с видеокартой загружалась за полторы минуты. В `Vagrantfile` добавлено `-vga std`: окна по-прежнему нет, потому что стоит `-display none`.
9. **Архитектура бокса.** Post-processor `vagrant` записал в `metadata.json` архитектуру хоста (`arm64`). Исправлено параметром `architecture = "amd64"`.
10. **rsync в госте.** Общая папка типа rsync требует `rsync` в ВМ. Она оказалась не нужна: shell-провижинер Vagrant сам копирует скрипт в ВМ, а архив забирается через `scp`.

## Выводы

- Packer описывает образ ВМ кодом: ISO, ответы установщика, provisioning и упаковку в Vagrant-бокс. Сборка повторяется одной командой, без ручной установки ОС.
- Vagrant описывает уже саму ВМ: ресурсы, сеть, провижининг. Из одного бокса можно поднять сколько угодно одинаковых машин.
- Docker-образ можно собрать для дистрибутива, которого нет в Docker Hub: хватает `debootstrap` и `tar`.
- Эмуляция чужой архитектуры работает, но медленно и требовательна к памяти: при свободной памяти установка занимает около 30 минут, а под нехваткой памяти — несколько часов. На Linux с KVM это заняло бы 5–10 минут.
