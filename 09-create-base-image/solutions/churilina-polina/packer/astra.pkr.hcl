# Сборка Vagrant-бокса Astra Linux SE 1.8 в два этапа:
#   1) packer build -only='install.*' .  — автоматическая установка с ISO, VM выключается сама
#   2) packer build -only='box.*' .      — загрузка с готового диска, provisioning, упаковка в astra18.box
packer {
  required_plugins {
    qemu = {
      source  = "github.com/hashicorp/qemu"
      version = ">= 1.1.0"
    }
    vagrant = {
      source  = "github.com/hashicorp/vagrant"
      version = ">= 1.1.0"
    }
  }
}

variable "iso_path" {
  type        = string
  description = "Установочный образ Astra Linux 1.8 с debian-installer"
  default     = "iso/installation-1.8.7.65-27.10.2026_12.17-di.iso"
}

variable "iso_checksum" {
  type        = string
  description = "SHA256 образа, опубликован рядом с ним на dl.astralinux.ru"
  default     = "sha256:4932f746d02a79a03bcc402c2d6c1224097fa15f427c1f41e893edf89959e07e"
}

# x86_64 на Apple Silicon: аппаратного ускорения для чужой архитектуры нет,
# поэтому tcg (программная эмуляция) в несколько потоков.
# На Linux x86_64 с KVM поставить "kvm".
variable "accel" {
  type    = string
  default = "tcg,thread=multi"
}

variable "cpus" {
  type    = number
  default = 4
}

locals {
  # Общие параметры VM для обоих этапов
  qemu_common_args = [["-accel", var.accel]]
}

# Этап 1. Установка. Графическое меню загрузчика Astra под tcg зависает,
# поэтому ядро и initrd установщика (scripts/extract-installer.sh) QEMU
# загружает напрямую, а параметры автоустановки передаются через -append.
source "qemu" "install" {
  qemu_binary  = "qemu-system-x86_64"
  accelerator  = "none"
  machine_type = "pc"
  cpu_model    = "max"
  cpus         = var.cpus
  memory       = 4096
  qemuargs = concat(local.qemu_common_args, [
    ["-kernel", "iso/vmlinuz"],
    ["-initrd", "iso/initrd.gz"],
    ["-append", "auto=true priority=critical astra-license/license=true hw-detect/load_firmware=false astra_install=1 net.ifnames=1 nomodeset preseed/url=http://{{ .HTTPIP }}:{{ .HTTPPort }}/preseed.cfg locale=en_US.UTF-8 keymap=us hostname=astra domain=local"],
  ])

  iso_url      = var.iso_path
  iso_checksum = var.iso_checksum

  vm_name          = "astra18-installed.qcow2"
  output_directory = "output-install"
  format           = "qcow2"
  disk_size        = "20G"
  disk_interface   = "virtio"
  net_device       = "virtio-net"
  headless         = true
  http_directory   = "http"

  # По SSH на этом этапе не подключаемся: preseed выключает VM после установки,
  # Packer просто ждёт выключения
  communicator     = "none"
  shutdown_timeout = "4h"
}

# Этап 2. Подготовка бокса с уже установленного диска
source "qemu" "box" {
  qemu_binary  = "qemu-system-x86_64"
  accelerator  = "none"
  machine_type = "pc"
  cpu_model    = "max"
  cpus         = var.cpus
  memory       = 4096
  qemuargs     = local.qemu_common_args

  disk_image       = true
  iso_url          = "output-install/astra18-installed.qcow2"
  iso_checksum     = "none"
  use_backing_file = false

  vm_name          = "astra18.qcow2"
  output_directory = "output-box"
  format           = "qcow2"
  disk_interface   = "virtio"
  net_device       = "virtio-net"
  headless         = true
  skip_resize_disk = true

  ssh_username     = "vagrant"
  ssh_password     = "vagrant123"
  ssh_timeout      = "1h"
  shutdown_command = "sudo shutdown -P now"
}

build {
  name    = "install"
  sources = ["source.qemu.install"]
}

build {
  name    = "box"
  sources = ["source.qemu.box"]

  # Ключ Vagrant: бокс должен пускать по нему пользователя vagrant
  provisioner "file" {
    source      = "http/vagrant.pub"
    destination = "/tmp/vagrant.pub"
  }

  provisioner "shell" {
    execute_command = "sudo sh -eux '{{ .Path }}'"
    inline = [
      "install -d -m 700 -o vagrant -g vagrant /home/vagrant/.ssh",
      "install -m 600 -o vagrant -g vagrant /tmp/vagrant.pub /home/vagrant/.ssh/authorized_keys",
      # Установщик привязал DHCP к имени ens3, а у Vagrant сетевая карта в другом
      # слоте PCI и получает другое имя. systemd-networkd настраивает DHCP на любом en*
      "printf '[Match]\\nName=en*\\n\\n[Network]\\nDHCP=yes\\n\\n[DHCPv4]\\nUseDNS=no\\n' > /etc/systemd/network/20-dhcp.network",
      "sed -i '/ens3/d' /etc/network/interfaces",
      "systemctl enable systemd-networkd",
      # Встроенный DNS QEMU user-net (10.0.2.3) на macOS не отвечает,
      # поэтому DNS-серверы публичные и прописаны статически
      "printf 'nameserver 77.88.8.8\\nnameserver 8.8.8.8\\n' > /etc/resolv.conf",
      "getent hosts dl.astralinux.ru",
      # После установки apt смотрит только на диск, подключаем сетевой репозиторий
      "echo 'deb https://dl.astralinux.ru/astra/stable/1.8_x86-64/repository-main/ 1.8_x86-64 main contrib non-free' > /etc/apt/sources.list",
      "apt-get update",
      "DEBIAN_FRONTEND=noninteractive apt-get install -y docker.io debootstrap",
      "usermod -aG docker vagrant",
      "apt-get clean"
    ]
  }

  post-processor "vagrant" {
    output = "astra18.box"
    # Иначе в metadata.json попадёт архитектура хоста (arm64 на Apple Silicon)
    architecture = "amd64"
  }
}
