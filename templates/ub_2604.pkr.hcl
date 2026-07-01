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
  boot_wait = "5s"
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
  communicator = "ssh"
  ssh_username = var.linux_username
  ssh_password = var.linux_password
  ssh_timeout  = "30m"

  // No vCenter, so no Content Library: leave the built VM as a local template on the host.
  convert_to_template = true
}

build {
  sources = ["sources.vsphere-iso.ub_2604"]

  // Always staged so it's one flag flip away from running - not executed by
  // default. scripts/ubuntu_2604 handles: netplan cleanup, CIS fstab options,
  // GRUB apparmor/audit params, and the legacy ssh-rsa sshd workaround.
  provisioner "file" {
    source      = "../scripts/ubuntu_2604"
    destination = "/tmp/ubuntu_2604"
  }

  provisioner "shell" {
    environment_vars = [
      "SSH_PASS=${var.linux_password}"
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
}
