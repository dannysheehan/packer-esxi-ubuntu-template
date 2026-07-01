source "vsphere-iso" "ub_2604" {
  // Connection: pointed directly at the standalone ESXi host, not a vCenter.
  vcenter_server      = var.esxi_host
  username            = var.esxi_username
  password            = var.esxi_password
  insecure_connection = var.esxi_insecure_connection
  datacenter          = var.esxi_datacenter

  // Standalone ESX Host placement: set `host`, omit `cluster`.
  // https://github.com/vmware/packer-plugin-vsphere/blob/main/docs/builders/vsphere-iso.mdx#standalone-esx-hosts
  host                           = var.esxi_host
  datastore                      = var.esxi_datastore
  set_host_for_datastore_uploads = true
  remote_cache_overwrite         = true

  // VM Info:
  vm_name       = "poc-ubuntu2604-${var.commit_id}"
  guest_os_type = "ubuntu64Guest"
  CPUs          = 1
  RAM           = 4096
  network_adapters {
    network      = var.esxi_network
    network_card = "vmxnet3"
  }
  disk_controller_type = ["pvscsi"]
  storage {
    // The CIS LVM layout in http/ub_2604/user-data needs ~37G for its
    // fixed-size volumes before root even gets a share of the disk.
    disk_size             = 61440
    disk_thin_provisioned = true
  }
  http_directory = "../http/ub_2604"

  // ISO Info: official public Ubuntu 26.04 LTS server image.
  // Checksum verified directly against https://releases.ubuntu.com/26.04/SHA256SUMS
  iso_checksum = "sha256:dec49008a71f6098d0bcfc822021f4d042d5f2db279e4d75bdd981304f1ca5d9"
  iso_url      = "https://releases.ubuntu.com/26.04/ubuntu-26.04-live-server-amd64.iso"

  // Boot Info:
  // GRUB timing varies between ESXi hosts and ISO revisions; if the boot
  // command is typed before the GRUB prompt is ready, raise this first. The
  // QEMU source uses 10s for the same reason.
  boot_wait = "10s"
  boot_command = [
    "c<wait>",
    "linux /casper/vmlinuz --- autoinstall ds=\"nocloud-net;seedfrom=http://{{.HTTPIP}}:{{.HTTPPort}}/\"",
    "<enter><wait>",
    "initrd /casper/initrd",
    "<enter><wait>",
    "boot",
    "<enter>"
  ]

  // SSH Connection info
  // These must match the static identity block in http/ub_2604/user-data, or
  // the OS installs but Packer can't log in to provision it.
  communicator = "ssh"
  ssh_username = var.linux_username
  ssh_password = var.linux_password
  ssh_timeout  = "30m"

  // Shut the guest down cleanly before conversion instead of relying on an
  // implicit forced power-off.
  shutdown_command = "echo '${var.linux_password}' | sudo -S shutdown -P now"
  shutdown_timeout = "5m"

  // No vCenter, so no Content Library: leave the built VM as a local template on the host.
  convert_to_template = true
}

build {
  sources = ["sources.vsphere-iso.ub_2604"]

  // --- Patch the base OS (runs first) ----------------------------------------
  // Bake current package updates into the template so every clone starts patched,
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

  // Always staged so it's one flag flip away from running - not executed by
  // default. scripts/ubuntu_2604 handles: netplan cleanup, CIS fstab options,
  // GRUB apparmor/audit params, and the legacy ssh-rsa sshd workaround.
  provisioner "file" {
    source      = "../scripts/ubuntu_2604"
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

  provisioner "shell" {
    inline = [
      "echo POC build succeeded: $(hostname), $(lsb_release -ds)",
      "systemctl is-active --quiet open-vm-tools && echo open-vm-tools: active"
    ]
  }

  // Staged for the cleanup step below: a oneshot unit that regenerates the SSH
  // host keys on first boot. cloud-init is DISABLED on autoinstall-built images,
  // so (unlike a cloud image) it will NOT regenerate the keys we strip below -
  // this unit does, before sshd can start.
  provisioner "file" {
    source      = "../scripts/regenerate-ssh-host-keys.service"
    destination = "/tmp/regenerate-ssh-host-keys.service"
  }

  // Template hygiene, always runs last. convert_to_template clones this VM, so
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
