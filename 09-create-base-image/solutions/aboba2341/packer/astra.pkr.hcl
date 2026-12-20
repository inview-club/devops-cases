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

variable "image_url" {
  type        = string
  description = "Локальный путь или URL к официальному cloud-init образу Astra Linux SE 1.8.7 (qcow2)"
  default     = "images/alse-1.8.7-base-cloudinit-mg16.7.0-amd64.qcow2"
}

variable "image_checksum" {
  type        = string
  description = "SHA256 официального образа alse-1.8.7-base-cloudinit-mg16.7.0-amd64.qcow2"
  default     = "sha256:fa4de2be6104f6e3080926dda2c3902696fcab84cbec70696f90eb32140917db"
}

# На Apple Silicon (arm64) для x86_64 используется программная эмуляция TCG;
# на Linux x86_64 можно передать -var accel=kvm
variable "accel" {
  type    = string
  default = "tcg,thread=multi"
}

variable "cpus" {
  type    = number
  default = 2
}

variable "memory" {
  type    = number
  default = 2048
}

source "qemu" "astra18" {
  qemu_binary  = "qemu-system-x86_64"
  accelerator  = "none"
  machine_type = "pc"
  cpu_model    = "max"
  cpus         = var.cpus
  memory       = var.memory

  qemuargs = [
    ["-accel", var.accel],
    ["-vga", "std"],
  ]

  disk_image       = true
  iso_url          = var.image_url
  iso_checksum     = var.image_checksum
  use_backing_file = false

  cd_label = "cidata"
  cd_files = [
    "cloud-init/meta-data",
    "cloud-init/user-data",
  ]

  vm_name          = "astra18.qcow2"
  output_directory = "output-astra18"
  format           = "qcow2"
  disk_interface   = "virtio"
  net_device       = "virtio-net"
  skip_resize_disk = true
  headless         = true

  ssh_username     = "vagrant"
  ssh_password     = "vagrant123"
  ssh_timeout      = "30m"
  shutdown_command = "sudo shutdown -P now"
}

build {
  name    = "astra18"
  sources = ["source.qemu.astra18"]

  provisioner "shell" {
    execute_command = "sudo sh -eux '{{ .Path }}'"
    inline = [
      # Дожидаемся окончания cloud-init, чтобы не было гонки с apt/network
      "cloud-init status --wait || true",

      # Статический DNS (на macOS встроенный QEMU user-net DNS 10.0.2.3 может не отвечать)
      "mkdir -p /etc/cloud/cloud.cfg.d",
      "printf 'network: {config: disabled}\\n' > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg",
      "rm -f /etc/resolv.conf",
      "printf 'nameserver 77.88.8.8\\nnameserver 8.8.8.8\\n' > /etc/resolv.conf",

      # Универсальный DHCP через systemd-networkd для любого имени интерфейса (en*)
      "printf '[Match]\\nName=en*\\n\\n[Network]\\nDHCP=yes\\n\\n[DHCPv4]\\nUseDNS=no\\n' > /etc/systemd/network/20-vagrant-dhcp.network",
      "systemctl enable systemd-networkd",

      # Официальный сетевой репозиторий Astra Linux SE 1.8 + установка debootstrap, docker.io, rsync
      "echo 'deb https://dl.astralinux.ru/astra/stable/1.8_x86-64/repository-main/ 1.8_x86-64 main contrib non-free' > /etc/apt/sources.list",
      "apt-get update",
      "DEBIAN_FRONTEND=noninteractive apt-get install -y debootstrap docker.io rsync ca-certificates",
      "usermod -aG docker vagrant",
      "apt-get clean",
      "rm -rf /var/lib/apt/lists/*",

      # Гарантируем права на SSH-ключи vagrant и очищаем cloud-init для чистого бокса
      "chmod 700 /home/vagrant/.ssh",
      "chmod 600 /home/vagrant/.ssh/authorized_keys",
      "chown -R vagrant:vagrant /home/vagrant/.ssh",
      "touch /etc/cloud/cloud-init.disabled",
    ]
  }

  post-processor "vagrant" {
    output       = "astra18.box"
    architecture = "amd64"
  }
}
