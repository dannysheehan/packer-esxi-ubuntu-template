# Ubuntu 26.04 Packer Builds — Standalone ESXi and Local KVM/QEMU

Builds Ubuntu 26.04 LTS VM images with [HashiCorp Packer](https://www.packer.io/).
The primary path builds a VM template on a standalone ESXi host using the
[`vsphere-iso`](https://github.com/vmware/packer-plugin-vsphere) plugin. A
second local path builds a KVM/QEMU `qcow2` image on the workstation using the
official [`qemu`](https://developer.hashicorp.com/packer/integrations/hashicorp/qemu)
plugin.

This started as a proof-of-concept to validate a CIS-hardened Ubuntu 26.04
build pipeline against a home-lab ESXi host before running it anywhere that
matters. The QEMU build exists as a local fallback and validation path when ESXi
licensing blocks API write operations.

> **New to Packer or QEMU/KVM?** Start with [QEMU.md](QEMU.md) — a beginner's
> guide with diagrams that walks through the local build and how to smoke-test
> the produced image by booting it.

## Why `vsphere-iso`, not `vmware-iso`

The obvious-looking option for "no vCenter, just an ESXi box" is the
`vmware-iso` builder's SSH-driven remote mode (`remote_type = "esx5"`). That
mode was **removed in `packer-plugin-vmware` v2.0.0+** — the plugin's own docs
say VMware ESX is no longer supported and point at the vSphere plugin instead.

The current supported path is `vsphere-iso` pointed directly at the ESXi host
instead of at vCenter. The plugin documents this explicitly as ["Standalone
ESX Hosts"](https://github.com/vmware/packer-plugin-vsphere/blob/main/docs/builders/vsphere-iso.mdx#standalone-esx-hosts):
set `host`, don't set `cluster`. See `templates/ub_2604.pkr.hcl`.

A standalone ESXi host still exposes the vSphere API on port 443, but the
license assigned to the host still matters. A free/restricted ESXi license can
allow login while blocking write operations Packer needs, such as datastore ISO
upload and VM creation. Use evaluation mode with time remaining, or a paid
vSphere license that permits API write operations.

### vSphere plugin version pin

This template pins `packer-plugin-vsphere` to `2.1.2` in
`templates/main.pkr.hcl`. Newer plugin versions may look attractive, but
`2.2.0` performs a mandatory REST API session login during initial connection.
On at least some standalone ESXi hosts, the SOAP `/sdk` endpoint accepts login
and is sufficient for the VM lifecycle operations used here, while
`/rest/com/vmware/cis/session` returns `400 Bad Request`. The visible Packer
failure is:

```text
failed to login to REST API: 400 Bad Request:
```

That error happens before ISO download, VM creation, or Ubuntu autoinstall. It
does **not** mean you need to pre-download an Ubuntu repository or ISO.
Packer downloads the configured public ISO URL into its local `packer_cache/`
when the build reaches the ISO phase.

### If the vSphere API is blocked in your environment

If your host has the API firewalled or otherwise unreachable, the documented
fallback is Packer's official `qemu` builder against KVM/QEMU instead. Not
included in the primary ESXi template. This repo also includes a local QEMU
template under `templates/qemu/`.

### ESXi licensing notes

If Packer fails while uploading the ISO with:

```text
ServerFaultCode: Current license or ESXi version prohibits execution of the requested operation.
```

the host is reachable and authenticated, but its current ESXi license does not
permit the write operation Packer requested. This is commonly seen with free or
otherwise restricted ESXi licensing.

In the standalone ESXi Host Client, check **Manage → Licensing**. If evaluation
time remains, you can usually return to evaluation mode by removing the assigned
license:

1. Open `https://<esxi-host>/ui`.
2. Log in as `root`.
3. Go to **Manage → Licensing**.
4. Click **Remove license** and confirm.
5. Verify the host now shows **Evaluation Mode**.

Evaluation mode is normally limited to the original ESXi evaluation period. If
that period has expired, removing a free license will not create a fresh
evaluation window; use a valid paid/evaluation license or a different build
path.

## Repository layout

```text
templates/
  main.pkr.hcl                     # required_plugins block
  variables.pkr.hcl                # all input variables
  ub_2604.pkr.hcl                  # the vsphere-iso source + build block
  variables.pkrvars.hcl.example    # copy to variables.auto.pkrvars.hcl
  qemu/
    main.pkr.hcl                   # qemu required_plugins block
    variables.pkr.hcl              # local QEMU input variables
    ub_2604_qemu.pkr.hcl           # qemu source + build block
    variables.pkrvars.hcl.example  # optional local QEMU overrides
http/ub_2604/
  meta-data                        # empty, required by the nocloud-net datasource
  user-data                        # cloud-init autoinstall config (CIS LVM layout)
scripts/
  ubuntu_2604                      # post-install hardening script, staged but
                                    # disabled by default (see "Provisioning")
```

## Requirements

### 1. The ESXi host

1. **Version**: any reasonably recent ESXi (6.7+) with the vSphere API
   enabled — enabled by default unless Lockdown Mode is on.
2. **Credentials**: `root`, or an account with privileges to create/power on
   VMs and upload files to the datastore.
3. **Confirm the API is reachable**: browse to `https://<esxi-host>/ui` and
   log in with the same credentials you'll give Packer. If that works, the
   API works too — it's the same endpoint.
4. **Lockdown Mode must be off**: *Manage → Security & users → Lockdown
   Mode*. If it's enabled, the API rejects Packer's connection even with
   correct credentials.
5. **Datastore name**: *Storage* tab in the ESXi UI — copy the exact name,
   it's case-sensitive.
6. **Network/portgroup name**: *Networking → Port groups* — defaults to
   `VM Network` if you haven't renamed it.
7. **Free space**: at least ~65GB free on the datastore (the VM's disk is
   60GB, thin-provisioned, plus the CIS LVM layout needs ~37GB of that
   allocated before root gets a share — see "Debugging" if a build fails
   partway through partitioning).
8. **License**: evaluation mode with time remaining, or a paid/evaluation
   vSphere license that permits API write operations. Free/restricted ESXi
   licensing can allow login but block datastore upload or VM creation.
9. **Self-signed certificate**: ESXi's default cert isn't CA-signed. The
   template already sets `insecure_connection = true` to tolerate this — no
   action needed.

### 2. The Packer host (your desktop)

1. **Install Packer** (packer.io downloads, or your distro's package
   manager). Verify with `packer version` — 1.10+ needed for this HCL2
   template.
2. **Network path to the ESXi host on TCP/443** — test with
   `curl -k https://<esxi-host>/`.
3. **Network path *back* from the ESXi VM to your desktop.** This is the
   part people miss: during autoinstall, the freshly-booted VM fetches its
   cloud-init config from an HTTP server Packer spins up locally on your
   desktop, *before Ubuntu is even installed*. That means:
   - Your desktop and the ESXi host's VM network must be able to route to
     each other — same LAN, or a routed VLAN with nothing blocking it.
   - If your desktop has multiple interfaces (Wi-Fi + Ethernet + VPN, etc.),
     Packer might bind its HTTP server to the wrong one. Set
     `http_bind_address` in `templates/ub_2604.pkr.hcl` if the VM can't
     reach it.
   - A local firewall (ufw, etc.) needs to allow inbound connections on
     Packer's ephemeral HTTP port range (8000–9000 by default) from the
     ESXi host's subnet.
4. **~3GB free local disk space** for the ISO cache (`packer_cache/`,
   gitignored).
5. **Internet access** — to download the Ubuntu ISO from
   `releases.ubuntu.com`, and for `packer init` to fetch the `vsphere`
   plugin.
6. **Use the pinned vSphere plugin** — run `packer init -upgrade main.pkr.hcl`
   from `templates/` after cloning or after changing plugin constraints, so
   Packer installs the pinned `packer-plugin-vsphere` version.

### 3. The local QEMU/KVM host

The QEMU build runs locally and does not contact ESXi.

1. **QEMU/KVM packages**: on Ubuntu, install the local virtualization tools:

   ```sh
   sudo apt update
   sudo apt install qemu-system-x86 qemu-utils libvirt-daemon-system libvirt-clients bridge-utils cpu-checker
   ```

   The Packer build itself uses `qemu-system-x86_64` and `qemu-img`. The
   libvirt packages are useful for local KVM administration and later image
   testing/import workflows. These images target headless, SSH-only servers,
   so no graphical console tooling is needed — watch a build via `serial.log`
   (see below) and interact with the finished image over SSH.

2. **KVM access**: `/dev/kvm` should exist and the user running Packer should
   be in a group that can read/write it, commonly `kvm`.

   ```sh
   kvm-ok
   ls -l /dev/kvm
   groups
   sudo usermod -aG kvm,libvirt "$USER"
   ```

   Log out and back in after changing group membership.

3. **Disk space**: the output is a 60GB virtual disk image, usually sparse
   `qcow2`, plus temporary installer/cache files.
4. **Internet access**: required to download the Ubuntu ISO and install any
   packages during the guest build.

## Configuration

```sh
cd templates
cp variables.pkrvars.hcl.example variables.auto.pkrvars.hcl
# edit variables.auto.pkrvars.hcl with your real ESXi details
```

`variables.auto.pkrvars.hcl` is gitignored — Packer loads any
`*.auto.pkrvars.hcl` file automatically, no `-var` flags needed once it's
filled in.

| Variable | Default | Notes |
| --- | --- | --- |
| `esxi_host` | *(required)* | IP or FQDN. Used as both the API endpoint and VM placement host. |
| `esxi_username` | `root` | |
| `esxi_password` | *(required)* | |
| `esxi_insecure_connection` | `true` | Tolerates ESXi's self-signed cert. |
| `esxi_datacenter` | `ha-datacenter` | The hidden default datacenter object standalone ESXi hosts get. Leave as-is. |
| `esxi_datastore` | *(required)* | Exact, case-sensitive name. |
| `esxi_network` | `VM Network` | Exact, case-sensitive portgroup name. |
| `linux_username` | `packer` | Guest OS SSH user Packer provisions/connects as. |
| `linux_password` | `packer` | Disposable — see "Security notes". |
| `commit_id` | `poc` | Appended to the VM name so repeat builds don't collide. |
| `run_provisioning_script` | `false` | See "Provisioning" below. |
| `update_packages` | `true` | Bake a full `apt-get dist-upgrade` into the image (runs first). Set `false` for offline/reproducible builds. |
| `enable_legacy_ssh_rsa` | `false` | Opt-in to the insecure `ssh-rsa` sshd workaround in `scripts/ubuntu_2604`. |

## Running the ESXi Build

```sh
cd templates
packer init main.pkr.hcl
packer fmt -check .
packer validate .
packer build .
```

On success the VM is converted to a local template directly on the ESXi host
(`convert_to_template = true`) — there's no Content Library involved, since
that's a vCenter-only feature that doesn't exist on a standalone host.

## Running the Local QEMU Build

```sh
cd templates/qemu
packer init main.pkr.hcl
packer fmt -check .
packer validate .
packer build .
```

On success the QEMU build writes a local `qcow2` image under
`templates/qemu/output-qemu-ubuntu2604-<commit_id>/`. It uses the same Ubuntu
server ISO and the same `http/ub_2604/user-data` autoinstall seed as the ESXi
build, but it installs `qemu-guest-agent` and removes `open-vm-tools` after
first SSH connection. The agent is not started during the Packer run because the
temporary QEMU VM does not attach a guest-agent channel; platforms such as
libvirt or Proxmox can start it when they boot the image with the proper channel
configured.

This path is useful for validating the Ubuntu autoinstall and provisioning flow
without ESXi API licensing. It does not produce an ESXi template directly; import
or conversion to another platform is a separate step.

### Smoke-testing the produced image

A successful build proves the pipeline works, but not that the resulting disk
boots and behaves on its own. `scripts/smoke-test-qcow2` boots the finished
image under QEMU/KVM (on a throwaway copy-on-write overlay, so the artifact is
never modified), waits for SSH, runs health checks — LVM layout, mountpoints,
swap, `qemu-guest-agent` present, `open-vm-tools` absent, regenerated
machine-id/host keys — then powers it off:

```sh
./scripts/smoke-test-qcow2            # newest built image, auto-selected
```

See [QEMU.md](QEMU.md) for a full walkthrough with diagrams.

If you rerun the same QEMU build, remove the existing output directory or use a
different `commit_id`; Packer refuses to build over an existing
`output-qemu-ubuntu2604-<commit_id>/` directory. For validation without removing
an existing artifact:

```sh
packer validate -var commit_id=validate .
```

## Monitoring the Local QEMU Build

The QEMU template writes the guest serial console to:

```text
templates/qemu/serial.log
```

This is the most useful first place to watch installer progress because it shows
Subiquity and curtin events such as storage partitioning, package installation,
postinstall work, and reboot.

```sh
cd templates/qemu
tail -f serial.log
```

Because these images target headless, SSH-only servers, the build exposes no
graphical console for human use. `serial.log` plus SSH into the finished image
is the intended workflow. The qemu builder does still open a temporary VNC
endpoint on `127.0.0.1` during a build — but only so Packer can type the initial
boot command; it is ephemeral, localhost-only, and torn down when the VM powers
off. Ignore it.

For Packer plugin or QEMU command-line debugging, enable Packer logs:

```sh
cd templates/qemu
PACKER_LOG=1 PACKER_LOG_PATH=packer-qemu-debug.log packer build .
```

Use `packer-qemu-debug.log` for builder/plugin failures such as QEMU launch
errors. Use `serial.log` for guest installer progress.

## Provisioning

By default the build only proves the pipeline itself works: ISO boot →
cloud-init autoinstall (with the full CIS LVM partition layout) → SSH → a
trivial shell check. `scripts/ubuntu_2604` — which fixes netplan, sets the CIS
fstab mount options, sets GRUB apparmor/audit boot params, and adds a legacy
ssh-rsa sshd compatibility workaround — is uploaded to every VM but **not
executed** unless you opt in:

```sh
packer build -var run_provisioning_script=true .
```

Recommended order: build once with the default (`false`) to confirm the
ISO/ESXi/cloud-init pipeline itself is sound, then rebuild with it `true` to
validate the hardening script.

## What's included vs. left out

This isn't a full copy of any larger internal pipeline it may have been
derived from — some things are generic and kept, some are org-specific and
dropped:

- **Kept**: the CIS-driven LVM partition layout (`http/ub_2604/user-data`) —
  separate volumes for `/`, `/home`, `/var`, `/var/tmp`, `/var/log`,
  `/var/log/audit`, `/opt`, and swap.
- **Kept, disabled by default**: `scripts/ubuntu_2604` (see "Provisioning").
- **Kept, on by default**: a full `apt-get dist-upgrade` as the first
  provisioner (`update_packages`, default `true`), so clones ship patched
  rather than at the ISO's package level. It runs noninteractively and uses
  `dist-upgrade` so kernel updates aren't held back. There is intentionally no
  mid-build reboot — a new kernel takes effect on the clone's first boot; add a
  reboot after the update block only if a later step must run on the new kernel
  (e.g. DKMS). The image is only as current as its build, so rebuild
  periodically to re-baseline.
- **Left out**: any internal package mirror or internal CA certificates (uses
  the public `releases.ubuntu.com` ISO and cloud-init's default mirror
  selection), any internal automation-account provisioning, and any
  internal-network-dependent compliance/acceptance testing.
- **Left out**: a fixed MAC address — the ESXi host assigns one
  automatically.

## Known deviations from the original script

`scripts/ubuntu_2604` fixes one bug relative to the script it was derived
from: the sshd config line originally piped a literal `#{SSH_PASS` string to
`sudo -S` instead of the actual password (a stray `#{` instead of `${...}`).
It went unnoticed there because Ubuntu autoinstall's default user gets
passwordless sudo, so the bad input to `sudo -S` was silently ignored. Fixed
here; if this script came from somewhere else, that source likely still has
the bug.

## Debugging / Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `401 Unauthorized` / `ServerFaultCode: Login failure` | Wrong `esxi_username`/`esxi_password`, or the account lacks privileges | Re-check credentials; confirm the same login works at `https://<esxi-host>/ui` |
| `failed to login to REST API: 400 Bad Request:` within a few milliseconds | `packer-plugin-vsphere` is likely newer than the pinned `2.1.2` and is trying to create a REST session against a standalone ESXi host that only accepts the SOAP path Packer needs here | From `templates/`, run `packer init -upgrade main.pkr.hcl`, then confirm `packer plugins installed` lists `github.com/vmware/vsphere` `v2.1.2`. This is not an Ubuntu ISO or repo download problem |
| `ServerFaultCode: Current license or ESXi version prohibits execution of the requested operation` during ISO upload or VM creation | ESXi accepted login but the current host license blocks the API write operation Packer needs | Check **Manage → Licensing** in the ESXi Host Client. If evaluation time remains, remove the assigned free/restricted license to return to evaluation mode. Otherwise assign a valid paid/evaluation license or use a non-vSphere build path such as `qemu` |
| `context deadline exceeded` / connection refused to the host on 443 | Network path blocked (firewall, VPN, wrong subnet) | `curl -k https://<esxi-host>/` from the Packer host; fix routing/firewall |
| Auth fails despite correct credentials | Lockdown Mode enabled | *Manage → Security & users → Lockdown Mode* → disable |
| `datastore '<name>' not found` | Name typo or case mismatch | Check the exact name in the ESXi UI *Storage* tab |
| `network '<name>' not found` | Name typo or case mismatch | Check *Networking → Port groups* |
| Build hangs at "Waiting for IP..." or the VM never leaves the GRUB/boot screen | VM can't reach Packer's local HTTP server to fetch its autoinstall config | Open the VM's console directly (ESXi web UI → select VM → *Console*) to see where it's actually stuck; check `http_bind_address` and routing between the VM network and your desktop |
| SSH times out after install | Autoinstall failed partway, or `linux_username`/`linux_password` doesn't match `http/ub_2604/user-data`'s `identity` block | Check the VM console for install errors |
| "not enough space" during partitioning | Datastore or VM disk too small for the LVM layout (~37GB needed before root) | Check `disk_size` in `ub_2604.pkr.hcl` against free datastore space |
| Build succeeds, but nothing in `scripts/ubuntu_2604` seems to have run | `run_provisioning_script` is `false` (the default) | Rebuild with `-var run_provisioning_script=true` |
| Need more detail on any of the above | — | `PACKER_LOG=1 PACKER_LOG_PATH=packer-debug.log packer build .` for full plugin/API request logs |

Since `vsphere-iso` builds run headless from Packer's perspective, the ESXi
web UI console (right-click the VM → *Console*, or *Launch Remote Console* if
you have VMRC installed) is the only way to watch installer progress live.

## Security notes

- `linux_username`/`linux_password` default to a disposable `packer`/`packer`
  — generated fresh for this project, not reused from anywhere else. Change
  it, or replace the cloud-init `identity.password` in
  `http/ub_2604/user-data` with `ssh_authorized_keys`, if you intend to keep
  the resulting host around for anything beyond a throwaway test.
- `esxi_insecure_connection = true` skips TLS certificate validation against
  the ESXi host. That's normal for a self-signed home-lab host, but don't
  point this at a host you don't control on a network you don't trust.

## License

MIT — see `LICENSE`. Fill in the copyright holder name before publishing;
it's currently a placeholder.

## AI-assisted development

The maintainer has used AI tools to help develop this project and update
its documentation. The maintainer decides which changes to merge and
remains responsible for the project.
