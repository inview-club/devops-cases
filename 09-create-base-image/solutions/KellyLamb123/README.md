# Лабораторная работа № 3 — Docker-образ Astra Linux на Mac

В этой работе я прошёл [кейс № 9 на уровне Advanced](https://github.com/inview-club/devops-cases/blob/main/09-create-base-image/README-ru.md): подготовил образ виртуальной машины через Packer, запустил её через Vagrant, собрал файловую систему Astra Linux и импортировал её в Docker на Mac. В конце контейнер запустился, внутри работает Bash и стоят нужные пакеты.

Главный подвох обнаружился ещё до сборки: мой Mac работает на Apple Silicon, а скачанная Astra — под x86_64. Поэтому гостевую систему запускал через QEMU с эмуляцией TCG. Графический интерфейс знатно тормозил, так что после настройки SSH дальше работал через терминал.

Решение лежит в форке `KellyLamb123/devops-cases`, ветка — `lab3-astra-advanced`. Файлы редактировал в VS Code, с репозиторием работал через GitHub Desktop. Ниже — ход работы, включая грабли, которые пришлось собрать по дороге.

## С чем стартовал

На Mac были установлены Packer 1.16.3, Vagrant 2.4.9, QEMU и qemu-img 11.1.3, плагин vagrant-qemu 0.8.0 и Docker Desktop. Для Packer использовал QEMU-плагин 1.1.8. Версии проверил до запуска машины, чтобы потом не гадать, чего не хватает.

![Версии Packer, Vagrant, QEMU и Docker на Mac](screenshots/1.png)

*Скриншот 1. Проверка инструментов на хосте. У Docker здесь архитектура ARM64 — это Docker на Mac, до гостевой Astra ещё не дошли.*

В папке решения остались три рабочих файла: [astra.pkr.hcl](astra.pkr.hcl), [Vagrantfile](Vagrantfile) и [scripts/prepare-vagrant.sh](scripts/prepare-vagrant.sh). Диски, SSH-ключ и архив файловой системы хранятся локально в `.work`, состояние Vagrant — в `.vagrant`. Эти каталоги исключены из Git.

Все команды для Mac ниже выполняются из папки этого решения. Команды для гостевой Astra и контейнера отмечены отдельно.

## Образ скачался как TAR — и это оказалось нормально

Старая ссылка на страницу загрузки EasyAstra возвращала 404. Через главную страницу портала нашёл образ Astra Linux SE 1.8.6.39 «Орёл». Скачался файл `Astra-Linux-1.8.6.39-SE-orel.tar`, хотя в задании речь шла об OVA.

Проверка содержимого сняла вопрос: внутри оказались OVF, диск VMDK и файл манифеста. Для дальнейшей работы нужен был сам диск, который я перевёл в QCOW2:

```bash
# На Mac, при подготовке с нуля
mkdir -p .work/source .work/packer

tar -tf "$HOME/Downloads/Astra-Linux-1.8.6.39-SE-orel.tar"
tar -xf "$HOME/Downloads/Astra-Linux-1.8.6.39-SE-orel.tar" \
  -C .work/source

qemu-img convert -p -f vmdk -O qcow2 \
  .work/source/Astra-Linux-1.8.6.39-SE-orel-disk001.vmdk \
  .work/packer/astra.qcow2
```

На раннем этапе проверяемый диск назывался `.work/astra-source.qcow2`; позже рабочий входной диск перенёс в `.work/packer/astra.qcow2`. На скриншоте ниже ещё старое имя. Проверка показала виртуальный размер 50 GiB, занятое место около 26,4 GiB и отсутствие ошибок структуры QCOW2.

![Проверка исходного диска QCOW2](screenshots/2.png)

*Скриншот 2. Исходный диск после конвертации: `No errors were found on the image`.*

Машине выделил 2 виртуальных процессора и 4 ГБ памяти. С графикой пришлось повозиться: отдельное окно сначала не появилось, а встроенный macOS «Общий экран» зависал при подключении к VNC без пароля. Подключиться получилось через TigerVNC. Пароль пользователя внутри Astra и пароль VNC — разные вещи; ввод пароля от `user` в окно VNC проблему не решал.

В гостевой системе понадобилось установить и включить SSH:

```bash
# Внутри Astra Linux
sudo apt-get update --error-on=any
sudo apt-get install -y openssh-server sudo
sudo systemctl enable --now ssh
systemctl is-active ssh
```

После ответа `active` подключался по SSH. Для пакетов и файлов графический рабочий стол больше не требовался.

## Packer: собралось, а выключаться не хочет

В [шаблоне Packer](astra.pkr.hcl) описал запуск исходного QCOW2 через QEMU. Сценарий [prepare-vagrant.sh](scripts/prepare-vagrant.sh) устанавливает публичный SSH-ключ, настраивает sudo для учебного пользователя и переводит загрузку в текстовый режим.

Первая ошибка возникла ещё при проверке шаблона: Packer не знал функцию `filesha256`. Контрольную сумму стал считать на Mac через `shasum` и передавать в переменную. Пароль исходного пользователя тоже передавал через переменную окружения, с вводом без отображения символов:

```bash
# На Mac, в zsh; исходная ВМ должна быть выключена
read -r -s "PKR_VAR_astra_password?Пароль пользователя user: "
export PKR_VAR_astra_password

PKR_VAR_source_sha256="$(shasum -a 256 .work/packer/astra.qcow2 | awk '{print $1}')"
export PKR_VAR_source_sha256

packer init astra.pkr.hcl
packer fmt astra.pkr.hcl
packer validate astra.pkr.hcl

set -o pipefail
packer build astra.pkr.hcl 2>&1 | tee .work/packer-final-build.log

unset PKR_VAR_astra_password
```

До сборки также подготовил локальную пару ключей `.work/id_ed25519` и `.work/id_ed25519.pub`. Публичный ключ Packer загружает в гостя, закрытый затем использует Vagrant.

Когда продолжил работу на следующий день, Packer встретил ошибкой `Output directory already exists`. Оказалось, каталог от предыдущего запуска уже лежал на месте. Для продолжения разделил вход и выход: исходный диск — `.work/packer/astra.qcow2`, результат — `.work/packer-final/astra.qcow2`. При новой сборке выходной каталог должен отсутствовать; готовый образ для обычного запуска Vagrant пересобирать не нужно.

Дальше Packer подключился по SSH, выполнил сценарий и дошёл до выключения машины. И тут — `sudo: a password is required`. Хотя проверка файла sudoers уже выдала `parsed OK`. Казалось бы, ну всё же настроено 🙃

Разобрался через `sudo -l`. Для пользователя действовали оба правила:

```text
(ALL) NOPASSWD: ALL
(ALL : ALL) ALL
```

Более позднее подходящее правило снова требовало пароль. То есть синтаксис файла был правильным, а нужного поведения не было. В первой успешной сборке машину пришлось выключить вручную через SSH. После этого Packer завершил работу за 7 минут 57 секунд и сохранил образ.

Затем исправил существующий сценарий: подключение правила `NOPASSWD` теперь добавляется в конец `/etc/sudoers`, после остальных правил. Конфигурация проверяется через `visudo`. В шаблон Packer добавил отдельную проверку `sudo -k` и `sudo -n /usr/bin/true`, чтобы кэш пароля больше не маскировал проблему.

Исправление применил и проверил на готовой машине: после сброса кэша sudo удалось получить root без пароля и выключить гостя. Полную сборку Packer после этой правки повторно не запускал. Поэтому красная строка в старом логе ниже осталась — это след той самой проблемы, а не скриншот новой полностью автоматической сборки.

```bash
# На Mac, после выключения ВМ
packer validate -syntax-only astra.pkr.hcl
bash -n scripts/prepare-vagrant.sh
qemu-img info .work/packer-final/astra.qcow2
qemu-img check .work/packer-final/astra.qcow2
```

![Завершение Packer и проверка полученного образа](screenshots/3.png)

*Скриншот 3. Packer сохранил результат в `.work/packer-final`, проверка QCOW2 ошибок не нашла. В логе видна ошибка автоматического выключения из первой сборки.*

## Vagrant поднялся. Потом «пропал» debootstrap

В [Vagrantfile](Vagrantfile) указал готовый диск через `qemu.image_path`, параметры QEMU и SSH-ключ. Отдельный box для этого способа запуска не понадобился. Через provisioning установил в гостевую Astra пакеты `docker.io` и `debootstrap`.

```bash
# На Mac
vagrant validate
vagrant up astra --provider=qemu
vagrant status
```

В статусе получил `astra running (qemu)`. Но до этого пришлось разобраться с сетью. Внутри машины был адрес `10.0.2.15`, маршрут через `10.0.2.2` и DNS `10.0.2.3`, а домен `download.astralinux.ru` не разрешался. Из-за этого `apt-get update` несколько раз повторял запросы и заканчивался ошибкой DNS.

В моём окружении помогло выключение VPN на Mac: после этого проверка имени и загрузка пакетов заработали. Поэтому на время `apt` и `debootstrap` оставлял VPN выключенным. Для локальных операций с дисками и Docker он не нужен. Это наблюдение по моей конфигурации: универсального правила «любой VPN ломает QEMU» из него не следует.

Ещё один затык появился при проверке установленных пакетов. Provisioning показывал версию debootstrap, а команда от обычного пользователя отвечала `команда не найдена`. Пакет никуда не пропал: `/usr/sbin` отсутствовал в пользовательском `PATH`. Проверку исправил, указав полный путь и sudo:

```bash
# На Mac; команды после -c выполняются внутри гостевой Astra
vagrant ssh astra -c 'set -e; uname -m; cat /etc/os-release; sudo -n id; sudo -n docker version; sudo -n /usr/sbin/debootstrap --version'
```

В результате получил Astra Linux 1.8, архитектуру `x86_64`, root через sudo без запроса пароля, работающие Docker Client и Server, а также debootstrap 1.0.132astra4+ci1. Версия Docker внутри гостя — 29.5.1.astra2; на первом скриншоте версия другая, потому что там проверялся Docker на Mac.

![Проверка Astra Linux, sudo, Docker и debootstrap через Vagrant](screenshots/4.png)

*Скриншот 4. Гость готов к сборке файловой системы. debootstrap находится по пути `/usr/sbin/debootstrap`.*

## Собрал отдельную файловую систему

После подключения через `vagrant ssh astra` создал базовую систему в `/var/docker-chroot`. В debootstrap указал архитектуру `amd64`, репозиторий Astra 1.8 и дополнительные пакеты `ncurses-term`, `nano`, `locales`:

```bash
# Внутри гостевой Astra; VPN на Mac выключен
sudo debootstrap \
  --arch=amd64 \
  --include=ncurses-term,nano,locales \
  --components=main,contrib,non-free \
  1.8_x86-64 \
  /var/docker-chroot \
  http://dl.astralinux.ru/astra/stable/1.8_x86-64/repository-main
```

Дождался сообщения `Base system installed successfully`. Затем проверил именно новую файловую систему через chroot: запускается ли Bash, что записано в `/etc/os-release` и установлены ли нужные пакеты.

```bash
# Внутри гостевой Astra
sudo chroot /var/docker-chroot /bin/bash -c '
set -e
/bin/bash --version
cat /etc/os-release
dpkg-query -W bash ncurses-term nano locales
'
```

Проверка прошла, после чего упаковал содержимое каталога в TAR. Использовал числовые UID/GID, чтобы сохранить владельцев файлов, и посчитал SHA-256 для проверки после передачи на Mac:

```bash
# Внутри гостевой Astra
sudo tar \
  --numeric-owner \
  --one-file-system \
  -C /var/docker-chroot \
  -cpf /var/tmp/astra-rootfs.tar \
  .

sudo chmod 0644 /var/tmp/astra-rootfs.tar
cd /var/tmp
sha256sum astra-rootfs.tar > astra-rootfs.tar.sha256
ls -lh astra-rootfs.tar astra-rootfs.tar.sha256
cat astra-rootfs.tar.sha256
```

Архив получился примерно на 531 МБ по выводу `ls -lh`. Это уже файловая система для будущего контейнера; целиком диск виртуалки в Docker не переносил.

![Завершение debootstrap, проверка chroot и создание TAR](screenshots/5.png)

*Скриншот 5. Базовая система установлена, пакеты проверены, архив и его контрольная сумма созданы.*

## Перенёс архив на Mac и импортировал в Docker

Вышел из SSH командой `exit`. На Mac получил параметры подключения от Vagrant и забрал архив вместе с файлом контрольной суммы:

```bash
# На Mac
vagrant ssh-config astra > .work/ssh-config

scp -F .work/ssh-config \
  astra:/var/tmp/astra-rootfs.tar \
  .work/

scp -F .work/ssh-config \
  astra:/var/tmp/astra-rootfs.tar.sha256 \
  .work/

(
  cd .work
  shasum -a 256 -c astra-rootfs.tar.sha256
)

vagrant halt astra
```

Получил `astra-rootfs.tar: OK`: при передаче архив не изменился. После этого виртуальную машину выключил. Дальше работал уже с Docker Desktop на Mac; обращения к репозиторию Astra закончились, поэтому для этих локальных действий VPN можно было включить обратно.

При импорте явно указал `linux/amd64`, поскольку содержимое архива собрано под x86_64. Также задал `PATH` и команду запуска `/bin/bash`:

```bash
# На Mac
docker image import \
  --platform linux/amd64 \
  --change 'ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' \
  --change 'CMD ["/bin/bash"]' \
  .work/astra-rootfs.tar \
  lab3/astra:1.8

docker image ls lab3/astra:1.8

docker image inspect \
  --format '{{.Os}}/{{.Architecture}} {{json .Config.Cmd}}' \
  lab3/astra:1.8
```

Образ появился с тегом `lab3/astra:1.8`. Проверка метаданных показала `linux/amd64 ["/bin/bash"]`.

![Проверка контрольной суммы и импортированного Docker-образа](screenshots/6.png)

*Скриншот 6. Контрольная сумма совпала, образ присутствует локально, архитектура и команда запуска заданы.*

## Финальная проверка: оно живое 🥳

Одного наличия образа в списке мало, поэтому запустил из него контейнер:

```bash
# На Mac
docker run --rm -it --platform linux/amd64 lab3/astra:1.8
```

В открывшейся оболочке выполнил:

```bash
# Уже внутри контейнера
uname -m
cat /etc/os-release
dpkg-query -W bash ncurses-term nano locales
printf 'Astra Linux container is running\n'
```

Получил `x86_64`, сведения об Astra Linux 1.8 и список установленных пакетов. Bash работает, команды выполняются. Для этого запуска гостевая машина с Vagrant уже не нужна — её файловая система прошла путь от debootstrap до локального Docker-образа.

![Запущенный контейнер Astra Linux с Bash и установленными пакетами](screenshots/7.png)

*Скриншот 7. Проверка внутри контейнера: архитектура, дистрибутив, пакеты и выполнение команды в оболочке.*

По дороге пришлось разобраться с эмуляцией другой архитектуры, VNC, DNS с VPN и порядком правил sudoers. Особенно показательной оказалась история с sudo: `parsed OK` ещё не означает, что команда действительно выполнится без пароля. После неё проверял поведение через `sudo -k` и `sudo -n`, а не только синтаксис.

После отправки решения через PR GitHub показал `Review required` и блокировку слияния до одобрения ревьюером с правами записи. На том этапе PR был отправлен на проверку; само сообщение не означало ошибку сборки лабораторной.

## Источники

- [Задание: кейс № 9](https://github.com/inview-club/devops-cases/blob/main/09-create-base-image/README-ru.md)
- [EasyAstra — исходный образ](https://easyastra.ru/)
- [Инструкция Astra Linux по созданию Docker-образов](https://wiki.astralinux.ru/pages/viewpage.action?pageId=120651784)
- [Документация Packer QEMU](https://developer.hashicorp.com/packer/integrations/hashicorp/qemu/latest/components/builder/qemu)
- [vagrant-qemu 0.8.0](https://github.com/ppggff/vagrant-qemu/tree/v0.8.0)
