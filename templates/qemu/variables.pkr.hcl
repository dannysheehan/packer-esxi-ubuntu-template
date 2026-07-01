variable "linux_username" {
  type      = string
  sensitive = true
  default   = "packer"
}

variable "linux_password" {
  type      = string
  sensitive = true
  default   = "packer"
}

variable "commit_id" {
  type        = string
  default     = "poc"
  description = "Short identifier appended to the local QEMU image name, so repeated test builds don't collide."
}

variable "qemu_accelerator" {
  type        = string
  default     = "kvm"
  description = "QEMU accelerator to use. For local Linux workstation builds this should normally be kvm."
}

variable "qemu_headless" {
  type        = bool
  default     = true
  description = "Run QEMU without opening a graphical console. Packer still uses VNC internally to type the boot command."
}

variable "qemu_memory" {
  type    = number
  default = 8192
  # Applies only to the throwaway installer VM (freed when the build ends); it
  # is not baked into the qcow2. Bumped from 4096 to reduce an intermittent
  # kernel oops in ovl_iterate_merged (overlayfs) during the Subiquity image
  # extract - a memory-pressure crash in the live installer's overlay/tmpfs that
  # wedges the install. At 4096 it hit roughly half of builds here; 8192 cleared
  # it. Lower it if the build host is RAM-constrained, at the risk of the oops.
  description = "Memory in MB for the temporary QEMU installer VM (not baked into the image). 8192 to avoid an intermittent installer overlayfs oops during image extract; safe to lower on RAM-constrained hosts."
}

variable "qemu_cpus" {
  type        = number
  default     = 1
  description = "vCPU count for the temporary QEMU installer VM."
}

variable "qemu_disk_size" {
  type        = string
  default     = "61440M"
  description = "Disk size for the output image. Keep this aligned with the CIS LVM layout in ../../http/ub_2604/user-data."
}

variable "run_provisioning_script" {
  type        = bool
  default     = false
  description = "Staged but disabled by default. The shared ../../scripts/ubuntu_2604 hardening script (netplan/fstab CIS options/GRUB/sshd) is always uploaded to the VM; set this to true to actually execute it. It is platform-neutral (the NIC name is discovered, not hardcoded), so it works on QEMU as well as ESXi."
}

variable "enable_legacy_ssh_rsa" {
  type        = bool
  default     = false
  description = "Opt-in to the insecure `PubkeyAcceptedKeyTypes +ssh-rsa` sshd workaround in ../../scripts/ubuntu_2604. Off by default; only enable for legacy automation clients that cannot do rsa-sha2/ed25519. Ignored unless run_provisioning_script is true."
}

variable "update_packages" {
  type        = bool
  default     = true
  description = "Run a full apt dist-upgrade during the build so the image ships patched instead of at the ISO's package level. Set false for an offline build or to pin an exact reproducible package set. The image reflects the patch level at build time, so rebuild periodically to re-baseline."
}
