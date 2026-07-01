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

  // --- Patch the base OS (runs first) ----------------------------------------
  // Bake current package updates into the image so every clone starts patched,
  // not at the (possibly months-old) ISO's package level. Gated by
  // update_packages (default true). Learning notes on the flags:
  //   * cloud-init status --wait first: on first boot cloud-init / apt timers can
  //     still hold the dpkg lock; wait so apt-get doesn't fail on a locked dpkg.
  //   * dist-upgrade, NOT `upgrade`: plain `upgrade` refuses to install packages
  //     that need new dependencies, so it silently skips kernel updates -
  //     dist-upgrade pulls them in, which is what a full patch needs.
  //   * DEBIAN_FRONTEND=noninteractive + Dpkg::Options=--force-conf{def,old}:
  //     auto-answer any changed-config-file prompt (keep the existing file)
  //     instead of hanging this headless build on an interactive question.
  //   * NEEDRESTART_MODE=a: let needrestart auto-restart services rather than
  //     popping its interactive "which services to restart?" menu mid-apt.
  //   * autoremove --purge: drop packages orphaned by the upgrade (old kernels).
  //   * No mid-build reboot: a new kernel takes effect on the clone's first boot
  //     and nothing later here needs it running. Add a reboot only if a later
  //     step must run on the new kernel (e.g. DKMS module builds).
  provisioner "shell" {
    environment_vars = ["SSH_PASS=${var.linux_password}"]
    inline = [
      "if [ \"${var.update_packages}\" != \"true\" ]; then echo 'update_packages=false - skipping OS update'; exit 0; fi",
      "cloud-init status --wait || true",
      "echo \"$SSH_PASS\" | sudo -S apt-get update",
      "echo \"$SSH_PASS\" | sudo -S NEEDRESTART_MODE=a DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade",
      "echo \"$SSH_PASS\" | sudo -S apt-get -y autoremove --purge"
    ]
  }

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

  // Same gating pattern as the ESXi build: always stage the shared hardening
  // script, run it only when run_provisioning_script=true. The script is
  // platform-neutral (discovers the NIC name rather than assuming ens192), so
  // it applies the same CIS fstab/GRUB/sshd changes here as on ESXi.
  provisioner "file" {
    source      = "../../scripts/ubuntu_2604"
    destination = "/tmp/ubuntu_2604"
  }

  provisioner "shell" {
    environment_vars = [
      "SSH_PASS=${var.linux_password}",
      "ENABLE_LEGACY_SSH_RSA=${var.enable_legacy_ssh_rsa}"
    ]
    inline = [
      "chmod +x /tmp/ubuntu_2604",
      "if [ \"${var.run_provisioning_script}\" = \"true\" ]; then echo '=== Running ubuntu_2604 ==='; /tmp/ubuntu_2604; else echo 'ubuntu_2604 staged at /tmp/ubuntu_2604 but not run (run_provisioning_script=false)'; fi"
    ]
  }

  // Staged for the cleanup step below: a oneshot unit that regenerates the SSH
  // host keys on first boot. cloud-init is DISABLED on autoinstall-built images,
  // so (unlike a cloud image) it will NOT regenerate the keys we strip below -
  // this unit does, before sshd can start.
  provisioner "file" {
    source      = "../../scripts/regenerate-ssh-host-keys.service"
    destination = "/tmp/regenerate-ssh-host-keys.service"
  }

  // Template hygiene, always runs last. The qcow2 is meant to be cloned, so
  // strip per-machine identity and build residue - otherwise every clone boots
  // with the same SSH host keys and machine-id. systemd regenerates machine-id
  // from the emptied file on boot; the regen unit installed here handles the
  // SSH host keys (cloud-init is disabled and can't).
  provisioner "shell" {
    environment_vars = ["SSH_PASS=${var.linux_password}"]
    inline = [
      "echo \"$SSH_PASS\" | sudo -S -v",
      "sudo install -m 0644 /tmp/regenerate-ssh-host-keys.service /etc/systemd/system/regenerate-ssh-host-keys.service",
      "sudo systemctl daemon-reload",
      "sudo systemctl enable regenerate-ssh-host-keys.service",
      "sudo rm -f /tmp/regenerate-ssh-host-keys.service",
      "sudo cloud-init clean --logs || true",
      "sudo rm -f /etc/ssh/ssh_host_*",
      "sudo truncate -s 0 /etc/machine-id",
      "sudo rm -f /var/lib/dbus/machine-id",
      "sudo apt-get clean",
      "sudo rm -rf /var/log/installer /tmp/ubuntu_2604",
      "rm -f ~/.bash_history",
      "sudo rm -f /root/.bash_history"
    ]
  }
}
