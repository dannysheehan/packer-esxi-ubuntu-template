# Ubuntu 26.04 Packer Build — Standalone ESXi

Builds an Ubuntu 26.04 LTS VM template on a standalone ESXi host (no vCenter
required) using [HashiCorp Packer](https://www.packer.io/) and the
[`vsphere-iso`](https://github.com/vmware/packer-plugin-vsphere) plugin.

This started as a proof-of-concept to validate a CIS-hardened Ubuntu 26.04
build pipeline against a home-lab ESXi host before running it anywhere that
matters.

## Why `vsphere-iso`, not `vmware-iso`

The obvious-looking option for "no vCenter, just an ESXi box" is the
`vmware-iso` builder's SSH-driven remote mode (`remote_type = "esx5"`). That
mode was **removed in `packer-plugin-vmware` v2.0.0+** — the plugin's own docs
say VMware ESX is no longer supported and point at the vSphere plugin instead.

The current supported path is `vsphere-iso` pointed directly at the ESXi host
instead of at vCenter. The plugin documents this explicitly as ["Standalone
ESX Hosts"](https://github.com/vmware/packer-plugin-vsphere/blob/main/docs/builders/vsphere-iso.mdx#standalone-esx-hosts):
set `host`, don't set `cluster`. See `templates/ub_2604.pkr.hcl`.

A standalone/free-licensed ESXi host still exposes the vSphere API on port 443
for basic VM lifecycle operations (create, power on, snapshot, template) — the
license only gates cluster-level features (DRS/HA/vMotion), not the API
itself.

### If the vSphere API is blocked in your environment

If your host has the API firewalled or otherwise unreachable, the documented
fallback is Packer's official `qemu` builder against KVM/QEMU instead. Not
included here.

## Repository layout

```text
templates/
  main.pkr.hcl                     # required_plugins block
  variables.pkr.hcl                # all input variables
  ub_2604.pkr.hcl                  # the vsphere-iso source + build block
  variables.pkrvars.hcl.example    # copy to variables.auto.pkrvars.hcl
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
8. **Self-signed certificate**: ESXi's default cert isn't CA-signed. The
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

## Running it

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
