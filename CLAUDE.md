# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Purpose

Packer configuration that builds an Ubuntu 26.04 LTS VM template directly
against a **standalone ESXi host** (no vCenter). It's a small, self-contained
proof-of-concept repo — there is no CI/CD here, no test suite, and no
application code. Everything is Packer HCL2, a cloud-init autoinstall config,
and one provisioning shell script.

See `README.md` for the full requirements checklist (ESXi host setup, network
prerequisites between the Packer host and the ESXi VM network) and a
troubleshooting table — read it before assuming a build failure is a config
bug versus an environment/network issue.

## Commands

```sh
cd templates
packer init main.pkr.hcl        # fetch the vsphere plugin
packer fmt -check .             # formatting check
packer validate .               # requires esxi_host/esxi_password/esxi_datastore,
                                 # either via variables.auto.pkrvars.hcl or -var flags
packer build .                  # actually builds against real ESXi hardware
```

There's no `variables.auto.pkrvars.hcl` committed (gitignored, contains real
credentials) — copy `templates/variables.pkrvars.hcl.example` to create one
before running anything beyond `fmt`/`init`.

## Architecture

- **`templates/ub_2604.pkr.hcl`** is the only source/build definition. It uses
  the `vsphere-iso` builder pointed directly at the ESXi host as
  `vcenter_server` (standalone ESXi exposes the same vSphere API vCenter
  would, just without cluster-level features). Per the plugin's own
  documented "Standalone ESX Hosts" pattern: `host` is set, `cluster` is not.
- **No Content Library / OVF export** — `convert_to_template = true` leaves
  the finished VM as a local template directly on the host, since Content
  Library is a vCenter-only feature that doesn't exist on standalone ESXi.
- **`http/ub_2604/user-data`** drives Ubuntu's subiquity autoinstaller via the
  `nocloud-net` datasource. The disk layout is deliberate, not
  subiquity's default: a GPT disk with an LVM volume group (`vg_local`)
  carrying separate logical volumes for `/`, `/home`, `/var`, `/var/tmp`,
  `/var/log`, `/var/log/audit`, `/opt`, and swap — a CIS-style
  security-hardening partition scheme. If you change this, also update the
  `disk_size` in `ub_2604.pkr.hcl` (currently 60G — the fixed-size LVs alone
  need ~37G before root gets a share).
- **The autoinstall HTTP handoff is the most fragile part of this pipeline**:
  before Ubuntu is even installed, the booting VM fetches its cloud-init
  config from an HTTP server Packer stands up on the machine running Packer
  — not on the ESXi host. That means the ESXi host's VM network must be able
  to route back to wherever Packer is running. See `README.md`'s
  requirements/troubleshooting sections; this is the number one cause of a
  build that "hangs" with no useful error.
- **`scripts/ubuntu_2604` is staged but not executed by default.** The build
  always uploads it to `/tmp/ubuntu_2604` on the VM (via a `file`
  provisioner), then a `shell` provisioner conditionally runs it based on
  `var.run_provisioning_script` (default `false`). This two-phase design is
  intentional: validate the bare ISO/ESXi/cloud-init pipeline works before
  layering the hardening script on top, so a failure clearly belongs to one
  phase or the other. When editing the build block, preserve this gating —
  don't fold the script into the `scripts = [...]` list of a single
  unconditional shell provisioner.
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
