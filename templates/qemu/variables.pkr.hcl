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
  type        = number
  default     = 4096
  description = "Memory in MB for the temporary QEMU installer VM."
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
