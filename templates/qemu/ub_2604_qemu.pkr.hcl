source "qemu" "ub_2604" {
  // ISO Info: official public Ubuntu 26.04 LTS server image.
  // Checksum verified directly against https://releases.ubuntu.com/26.04/SHA256SUMS
  iso_checksum = "sha256:dec49008a71f6098d0bcfc822021f4d042d5f2db279e4d75bdd981304f1ca5d9"
  iso_url      = "https://releases.ubuntu.com/26.04/ubuntu-26.04-live-server-amd64.iso"

  // Local KVM/QEMU output.
  accelerator      = var.qemu_accelerator
  machine_type     = "q35"
  cpu_model        = "host"
  output_directory = "output-qemu-ubuntu2604-${var.commit_id}"
  vm_name          = "ubuntu-2604-${var.commit_id}.qcow2"
  format           = "qcow2"
  disk_size        = var.qemu_disk_size
  disk_interface   = "virtio-scsi"
  cdrom_interface  = "ide"
  headless         = var.qemu_headless
  qemuargs = [
    ["-serial", "file:serial.log"]
  ]

  // VM Info.
  cpus       = var.qemu_cpus
  memory     = var.qemu_memory
  net_device = "virtio-net"

  http_directory = "../../http/ub_2604"

  // Boot Info: same Subiquity nocloud-net path as the ESXi build.
  boot_wait = "10s"
  boot_command = [
    "c<wait>",
    "linux /casper/vmlinuz autoinstall ds=nocloud-net\\;s=http://{{.HTTPIP}}:{{.HTTPPort}}/ console=ttyS0,115200n8 ---",
    "<enter><wait>",
    "initrd /casper/initrd",
    "<enter><wait>",
    "boot",
    "<enter>"
  ]

  // SSH Connection info.
  communicator = "ssh"
  ssh_username = var.linux_username
  ssh_password = var.linux_password
  ssh_timeout  = "30m"

  shutdown_command = "echo '${var.linux_password}' | sudo -S shutdown -P now"
  shutdown_timeout = "5m"
}

build {
  sources = ["source.qemu.ub_2604"]

  provisioner "shell" {
    environment_vars = [
      "SSH_PASS=${var.linux_password}"
    ]
    inline = [
      "cloud-init status --wait || true",
      "echo \"$SSH_PASS\" | sudo -S apt-get update",
      "echo \"$SSH_PASS\" | sudo -S DEBIAN_FRONTEND=noninteractive apt-get install -y qemu-guest-agent",
      "echo \"$SSH_PASS\" | sudo -S apt-get purge -y open-vm-tools || true",
      "echo QEMU build succeeded: $(hostname), $(lsb_release -ds)",
      "dpkg-query -W qemu-guest-agent"
    ]
  }

  // Template hygiene, always runs last. The qcow2 is meant to be cloned, so
  // strip per-machine identity and build residue - otherwise every clone boots
  // with the same SSH host keys and machine-id. cloud-init (still installed)
  // regenerates host keys and machine-id on first boot of each clone.
  provisioner "shell" {
    environment_vars = ["SSH_PASS=${var.linux_password}"]
    inline = [
      "echo \"$SSH_PASS\" | sudo -S -v",
      "sudo cloud-init clean --logs || true",
      "sudo rm -f /etc/ssh/ssh_host_*",
      "sudo truncate -s 0 /etc/machine-id",
      "sudo rm -f /var/lib/dbus/machine-id",
      "sudo apt-get clean",
      "sudo rm -rf /var/log/installer",
      "rm -f ~/.bash_history",
      "sudo rm -f /root/.bash_history"
    ]
  }
}
