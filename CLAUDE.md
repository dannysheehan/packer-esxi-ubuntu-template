# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Purpose

Packer configuration that builds Ubuntu 26.04 LTS VM images. The primary path
builds a VM template directly against a **standalone ESXi host** (no vCenter).
There is also a local **KVM/QEMU** path for workstation-side validation when
ESXi licensing or API access blocks the vSphere workflow. It's a small,
self-contained proof-of-concept repo — there is no CI/CD here, no test suite,
and no application code. Everything is Packer HCL2, a cloud-init autoinstall
config, and one provisioning shell script.

See `README.md` for the full requirements checklist (ESXi host setup, local
QEMU/KVM setup, network prerequisites between the Packer host and the ESXi VM
network) and a troubleshooting table — read it before assuming a build failure
is a config bug versus an environment/network issue.

## Commands

```sh
cd templates
packer init main.pkr.hcl        # fetch the vsphere plugin
packer fmt -check .             # formatting check
packer validate .               # requires esxi_host/esxi_password/esxi_datastore,
                                 # either via variables.auto.pkrvars.hcl or -var flags
packer build .                  # actually builds against real ESXi hardware
```

```sh
cd templates/qemu
packer init main.pkr.hcl        # fetch the qemu plugin
packer fmt -check .
packer validate .
packer build .                  # builds a local qcow2 image via KVM/QEMU
```

There's no `variables.auto.pkrvars.hcl` committed (gitignored, contains real
credentials) — copy `templates/variables.pkrvars.hcl.example` to create one
before running the ESXi path beyond `fmt`/`init`. The QEMU path has defaults
and an optional `templates/qemu/variables.pkrvars.hcl.example` for local
overrides.

## Architecture

- **`templates/ub_2604.pkr.hcl`** is the ESXi source/build definition. It uses
  the `vsphere-iso` builder pointed directly at the ESXi host as
  `vcenter_server`. Per the plugin's own documented "Standalone ESX Hosts"
  pattern: `host` is set, `cluster` is not. The host license still matters:
  free/restricted ESXi can allow login while blocking datastore upload or VM
  creation.
- **`templates/qemu/ub_2604_qemu.pkr.hcl`** is the local KVM/QEMU
  source/build definition. It builds a `qcow2` image locally and does not
  contact ESXi. Keep it separate from `templates/` so `packer build .` in the
  ESXi directory does not unexpectedly launch both build types.
- **No Content Library / OVF export** — `convert_to_template = true` leaves
  the finished VM as a local template directly on the host, since Content
  Library is a vCenter-only feature that doesn't exist on standalone ESXi.
- **`http/ub_2604/user-data`** drives Ubuntu's subiquity autoinstaller via the
  `nocloud-net` datasource. The disk layout is deliberate, not
  subiquity's default: a GPT disk with an LVM volume group (`vg_local`)
  carrying separate logical volumes for `/`, `/home`, `/var`, `/var/tmp`,
  `/var/log`, `/var/log/audit`, `/opt`, and swap — a CIS-style
  security-hardening partition scheme. If you change this, also update the
  ESXi `disk_size` and QEMU `qemu_disk_size` defaults (currently 60G — the
  fixed-size LVs alone need ~37G before root gets a share).
- **The autoinstall HTTP handoff is the most fragile part of this pipeline**:
  before Ubuntu is even installed, the booting VM fetches its cloud-init
  config from an HTTP server Packer stands up on the machine running Packer
  — not on the ESXi host. For ESXi, that means the ESXi host's VM network must
  be able to route back to wherever Packer is running. For local QEMU, this is
  handled by the local QEMU/Packer networking path. These images target
  headless, SSH-only servers, so the QEMU build exposes no graphical console
  for human use — monitor via `serial.log` and SSH. Packer still opens a
  temporary, localhost-only VNC endpoint during a build purely to type the
  `boot_command`; it is ephemeral and not a feature to build on. See
  `README.md`'s requirements/troubleshooting sections.
- **`scripts/ubuntu_2604` is staged but not executed by default.** Both the
  ESXi and QEMU builds always upload it to `/tmp/ubuntu_2604` (via a `file`
  provisioner), then a `shell` provisioner conditionally runs it based on
  `var.run_provisioning_script` (default `false`). This two-phase design is
  intentional: validate the bare ISO/cloud-init pipeline works before layering
  the hardening script on top, so a failure clearly belongs to one phase or the
  other. When editing either build block, preserve this gating — don't fold the
  script into the `scripts = [...]` list of a single unconditional shell
  provisioner, and keep the gated run *before* the final template-hygiene
  cleanup provisioner. The script is platform-neutral (it discovers the primary
  NIC from the default route rather than assuming the VMware `ens192` name, and
  has no VMware-specific commands), so it applies the same CIS fstab/GRUB/sshd
  changes on QEMU as on ESXi. The script is platform-neutral: its netplan
  matches any `en*` NIC by glob (not the VMware `ens192` name, not a pinned
  interface) and it has no VMware-specific commands. The QEMU build separately
  installs `qemu-guest-agent` and purges `open-vm-tools` in its own provisioner;
  do not start the agent during the Packer run unless a QEMU guest-agent channel
  is also attached.
- **Package updates are baked in, before hardening.** Both builds run a full
  `apt-get dist-upgrade` as their *first* provisioner (gated by
  `var.update_packages`, default `true`) so clones ship patched rather than at
  the ISO's package level. It runs noninteractively (`DEBIAN_FRONTEND` +
  `--force-conf{def,old}` + `NEEDRESTART_MODE=a`) so a conffile/needrestart
  prompt can't hang the headless build, and uses `dist-upgrade` (not `upgrade`)
  so kernel updates aren't silently held back. **Reboot caveat:** a new kernel
  is common but there's intentionally no mid-build reboot — the clone boots it
  on first boot, and nothing later in the build needs it running. If you add a
  step that must run on the new kernel (DKMS, etc.), insert a `restart`/reboot
  provisioner *after* the update block. The image is only as current as its
  build time, so rebuild periodically to re-baseline.
- **No fixed MAC address, no CI concurrency handling** — this is a
  single-operator local tool, not a shared pipeline. Don't add that kind of
  machinery back in without a reason.

## Conventions

- Shell script changes should stay `shellcheck`-clean
  (`shellcheck scripts/ubuntu_2604`) and pass `bash -n`.
- Keep this repo free of any organization-specific identifiers (internal
  hostnames, internal mirrors, internal cert authorities, internal ticket
  URLs, etc.) — it's meant to be generic and publishable. If you're porting a
  fix in from elsewhere, generalize any such references rather than copying
  them verbatim.
