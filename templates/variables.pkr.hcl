variable "esxi_host" {
  type        = string
  description = "IP address or FQDN of the standalone ESXi host. Used both as the vSphere API endpoint (vcenter_server) and as the placement host, per the vsphere-iso plugin's documented 'Standalone ESX Hosts' pattern."
}

variable "esxi_username" {
  type      = string
  sensitive = true
  default   = "root"
}

variable "esxi_password" {
  type      = string
  sensitive = true
}

variable "esxi_insecure_connection" {
  type        = bool
  default     = true
  description = "Standalone ESXi hosts typically present a self-signed certificate."
}

variable "esxi_datacenter" {
  type        = string
  default     = "ha-datacenter"
  description = "Hidden default datacenter object name vSphere assigns to a host that isn't joined to vCenter. Leave as-is unless you know otherwise."
}

variable "esxi_datastore" {
  type        = string
  description = "Name of the datastore on the ESXi host to build the VM on."
}

variable "esxi_network" {
  type        = string
  default     = "VM Network"
  description = "Name of the portgroup/network on the ESXi host's virtual switch. 'VM Network' is the ESXi default if you haven't renamed it."
}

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
  description = "Short identifier appended to the VM name, so repeated test builds don't collide."
}

variable "run_provisioning_script" {
  type        = bool
  default     = false
  description = "Staged but disabled by default. The ubuntu_2604 script (netplan/fstab CIS options/GRUB/sshd fixes) is always uploaded to the VM; set this to true to actually execute it once the bare ISO+cloud-init+ESXi pipeline has been validated on its own."
}

variable "enable_legacy_ssh_rsa" {
  type        = bool
  default     = false
  description = "Opt-in to the insecure `PubkeyAcceptedKeyTypes +ssh-rsa` sshd workaround in scripts/ubuntu_2604. Off by default; only enable for legacy automation clients that cannot do rsa-sha2/ed25519."
}

variable "update_packages" {
  type        = bool
  default     = true
  description = "Run a full apt dist-upgrade during the build so the template ships patched instead of at the ISO's package level. Set false for an offline build or to pin an exact reproducible package set. The image reflects the patch level at build time, so rebuild periodically to re-baseline."
}
