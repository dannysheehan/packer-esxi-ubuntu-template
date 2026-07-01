# QEMU & Packer — A Beginner's Guide to the Local Build

This document is for people who are **new to Packer and QEMU/KVM**. It explains
what the moving parts are, how they fit together, how to build the local Ubuntu
image, and — importantly — how to **smoke-test the finished image by actually
booting it**.

If you just want the commands, jump to [Quick start](#quick-start). If you want
to understand *why*, read on.

---

## The mental model

Three things are easy to confuse when you're new. Here's what each one is:

| Thing | What it is | Analogy |
| --- | --- | --- |
| **QEMU** | A program that emulates a whole computer (CPU, disk, network) in software. | A "pretend PC" running as a process. |
| **KVM** | A Linux kernel feature that lets QEMU run guest code directly on your real CPU instead of emulating it — much faster. | A turbo button for QEMU. |
| **Packer** | An automation tool that *drives* QEMU to install an OS unattended and capture the result as a reusable disk image. | A robot that installs Ubuntu for you and hands you the disk. |

The **output** of a Packer run is a `qcow2` file — a single-file virtual hard
disk containing a fully installed Ubuntu. You can then boot that file in QEMU as
many times as you like.

```mermaid
flowchart LR
    ISO["Ubuntu ISO<br/>(installer)"] --> Packer
    Packer["Packer<br/>(automation)"] -->|drives| QEMU["QEMU + KVM<br/>(temporary VM)"]
    QEMU -->|installs onto| Disk["qcow2 disk image"]
    Packer -->|final artifact| Artifact["ubuntu-2604-*.qcow2"]

    subgraph host["Your workstation"]
        Packer
        QEMU
        Disk
        Artifact
    end
```

> **Key idea:** Packer only runs *once*, to produce the image. After that, the
> `qcow2` stands on its own — booting it later does **not** involve Packer.

---

## Prerequisites

You need a Linux workstation with virtualization enabled in the BIOS/UEFI, and
these packages (Ubuntu names):

```sh
sudo apt update
sudo apt install \
  qemu-system-x86 qemu-utils \
  libvirt-daemon-system libvirt-clients bridge-utils cpu-checker \
  sshpass
```

Check that KVM acceleration is available and that you can use it:

```sh
kvm-ok            # should say "KVM acceleration can be used"
ls -l /dev/kvm    # should exist
groups | tr ' ' '\n' | grep -qx kvm && echo "in kvm group" || \
  sudo usermod -aG kvm,libvirt "$USER"   # then log out/in
```

Without `/dev/kvm` everything still works, just **much** slower (pure software
emulation).

---

## The two phases

Building and testing are two separate phases. Keeping them separate makes
failures easy to localize: a build failure is Packer/installer; a smoke-test
failure is the finished image.

```mermaid
flowchart TD
    A["Phase 1: BUILD<br/>packer build"] --> B["ubuntu-2604-poc.qcow2"]
    B --> C["Phase 2: SMOKE TEST<br/>scripts/smoke-test-qcow2"]
    C --> D{"All checks<br/>pass?"}
    D -->|yes| E["Image is good ✅"]
    D -->|no| F["Investigate ❌<br/>(read serial log)"]
```

---

## Phase 1 — Build the image

The local QEMU build lives in [templates/qemu/](templates/qemu/).

```sh
cd templates/qemu
packer init main.pkr.hcl     # download the qemu plugin (first time only)
packer validate .            # sanity-check the config
packer build .               # build the image (takes several minutes)
```

By default the build proves the bare pipeline (ISO → autoinstall → SSH →
guest-agent). To also apply the shared CIS hardening script
([scripts/ubuntu_2604](scripts/ubuntu_2604) — fstab mount options, GRUB
apparmor/audit params, sshd tweaks), flip the gate:

```sh
packer build -var run_provisioning_script=true .
```

The script is always uploaded either way; the variable only controls whether it
runs. It's platform-neutral, so the same script serves the ESXi and QEMU builds.

### What happens during a build

The trickiest part for newcomers is the **autoinstall handoff**: before Ubuntu
is even installed, the booting VM downloads its answer file (`user-data`) from a
tiny web server that Packer starts on your machine.

```mermaid
sequenceDiagram
    participant P as Packer
    participant Q as QEMU VM
    participant H as Packer HTTP server
    participant S as SSH

    P->>Q: Boot Ubuntu installer ISO
    P->>Q: Type boot command over VNC (internal)
    Q->>H: Fetch user-data (autoinstall answers)
    H-->>Q: cloud-init config (disk layout, user, etc.)
    Q->>Q: Unattended install onto virtual disk
    Q->>Q: Reboot into installed system
    P->>S: Connect over SSH (packer/packer)
    P->>Q: Run provisioners (install qemu-guest-agent, cleanup)
    P->>Q: Shut down cleanly
    Note over P: Save disk as ubuntu-2604-poc.qcow2
```

On success you get:

```text
templates/qemu/output-qemu-ubuntu2604-poc/ubuntu-2604-poc.qcow2
```

To watch progress in another terminal, tail the guest serial console:

```sh
tail -f templates/qemu/serial.log
```

> These images target headless, SSH-only servers, so there is **no graphical
> console** to watch — `serial.log` plus SSH is the intended workflow.

---

## Phase 2 — Smoke-test the produced qcow2

"Smoke test" = boot the finished image for real and confirm the basics work.
This catches problems that a successful *build* can hide (e.g. the disk won't
boot on its own, a service is missing, the partition layout is wrong).

### The recommended way: the script

Use [scripts/smoke-test-qcow2](scripts/smoke-test-qcow2). With no arguments it
finds the newest built image automatically:

```sh
./scripts/smoke-test-qcow2
```

Example output:

```text
==> Image under test : .../output-qemu-ubuntu2604-poc/ubuntu-2604-poc.qcow2
==> Host SSH port    : 2222
==> Booting (headless, serial -> /tmp/tmp.XXXX/serial.log) ...
==> Waiting for SSH on 127.0.0.1:2222 (up to 180s) ... up.
==> Running in-guest health checks:
  guest: Ubuntu 26.04 LTS  host poc-ubuntu2604
  [PASS] LVM volume group vg_local present
  [PASS] mount present: /var/log/audit
  ...
  [PASS] qemu-guest-agent installed
  [PASS] open-vm-tools absent
==> SMOKE TEST PASSED
```

### What the script does (and why it's safe)

```mermaid
flowchart TD
    A["Find newest qcow2"] --> B["Create COW overlay<br/>(backing file = artifact)"]
    B --> C["Boot overlay headless<br/>QEMU + KVM, port-forward :22"]
    C --> D["Wait for SSH"]
    D --> E["Run in-guest checks<br/>over SSH (no sudo)"]
    E --> F["sudo poweroff"]
    F --> G["Delete overlay + temp files"]
    G --> H{"Any check<br/>failed?"}
    H -->|no| I["exit 0 ✅"]
    H -->|yes| J["print serial log<br/>exit 1 ❌"]
```

Two design choices worth understanding:

- **Copy-on-write overlay.** The script never boots the real artifact. It runs
  `qemu-img create -b <artifact>` to make a throwaway overlay and boots *that*,
  so the original `qcow2` stays byte-for-byte unchanged no matter what happens.
- **Auto free port.** If port `2222` is busy (e.g. a leftover VM), the script
  automatically advances to the next free port instead of failing.

### What it checks

| Check | Why it matters |
| --- | --- |
| Image boots to a login over SSH | Proves the disk is bootable standalone, not just inside Packer. |
| `vg_local` volume group + all mountpoints (`/`, `/home`, `/var`, `/var/tmp`, `/var/log`, `/var/log/audit`, `/opt`) | Confirms the CIS-style LVM layout from `user-data` actually took. |
| swap active | Swap volume mounted. |
| `qemu-guest-agent` installed, `open-vm-tools` absent | Confirms the QEMU provisioner ran (and didn't leave VMware tooling behind). |
| `machine-id` non-empty, SSH host keys present | Confirms first-boot regeneration works, so clones aren't identical. |

### Useful options

```sh
# Test a specific image
./scripts/smoke-test-qcow2 templates/qemu/output-qemu-ubuntu2604-poc/ubuntu-2604-poc.qcow2

# Keep the overlay + serial log for debugging instead of cleaning up
KEEP=1 ./scripts/smoke-test-qcow2

# Give a slow (TCG, no KVM) machine more time, more resources
BOOT_WAIT=360 MEM_MB=4096 CPUS=4 ./scripts/smoke-test-qcow2
```

---

## Power an image on and off

The smoke test boots, checks, and shuts down in one shot. When you instead want
to **leave a VM running** and log into it, use `scripts/qcow2-power`:

```sh
./scripts/qcow2-power on         # boot newest built image (headless, SSH forwarded)
./scripts/qcow2-power status     # RUNNING pid=... port=2222 image=...
./scripts/qcow2-power ssh        # log in (packer / packer)
./scripts/qcow2-power console    # tail the serial console
./scripts/qcow2-power off        # clean ACPI shutdown
```

Boot a specific image, or persist changes to the image instead of a throwaway
overlay:

```sh
./scripts/qcow2-power on templates/qemu/output-qemu-ubuntu2604-hardened/ubuntu-2604-hardened.qcow2
WRITABLE=1 ./scripts/qcow2-power on            # changes persist to the image
SSH_PORT=2250 MEM_MB=4096 CPUS=4 ./scripts/qcow2-power on
```

By default it boots a copy-on-write overlay, so the artifact is never modified
and changes are discarded on `off` (unless you set `WRITABLE=1`).

### The raw commands (no script)

Power **on** — throwaway overlay, headless, SSH on host port 2222, with a control
socket for a clean shutdown:

```sh
IMG=templates/qemu/output-qemu-ubuntu2604-hardened/ubuntu-2604-hardened.qcow2
qemu-img create -f qcow2 -F qcow2 -b "$(readlink -f "$IMG")" /tmp/vm.qcow2

qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -m 2048 -smp 2 \
  -drive file=/tmp/vm.qcow2,if=virtio,format=qcow2 \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22 -device virtio-net,netdev=n0 \
  -display none -serial file:/tmp/vm-serial.log \
  -monitor unix:/tmp/vm.monitor,server,nowait \
  -pidfile /tmp/vm.pid -daemonize

ssh -p 2222 packer@127.0.0.1        # log in (throwaway creds: packer / packer)
```

Power **off** — press the virtual ACPI power button so the guest shuts down
cleanly (no SSH needed):

```sh
echo system_powerdown | socat - UNIX-CONNECT:/tmp/vm.monitor   # if socat is installed
# ...or, from inside the guest:
ssh -p 2222 packer@127.0.0.1 'sudo poweroff'
# ...or hard-stop as a last resort:
kill "$(cat /tmp/vm.pid)"
```

---

## Poking around by hand

Sometimes you just want a quick shell with the console attached to your
terminal. Boot an overlay with `-nographic`:

```sh
# 1. Make a throwaway overlay so you don't dirty the artifact
qemu-img create -f qcow2 -F qcow2 \
  -b "$(readlink -f templates/qemu/output-qemu-ubuntu2604-poc/ubuntu-2604-poc.qcow2)" \
  /tmp/scratch.qcow2

# 2. Boot it, forwarding host port 2222 -> guest 22
qemu-system-x86_64 -enable-kvm -machine q35 -cpu host \
  -m 2048 -smp 2 \
  -drive file=/tmp/scratch.qcow2,if=virtio,format=qcow2 \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22 \
  -device virtio-net,netdev=n0 \
  -nographic

# 3. From another terminal (throwaway POC creds: packer / packer)
ssh -p 2222 packer@127.0.0.1
```

`-nographic` wires the guest's serial console to your terminal; press
`Ctrl-a x` to quit QEMU. Delete `/tmp/scratch.qcow2` when done.

---

## Troubleshooting

| Symptom | Likely cause / fix |
| --- | --- |
| `Could not set up host forwarding rule 'tcp:...:2222-...'` | Port already in use by a leftover VM. The script auto-advances; for a manual boot pick another port (`2223`). Find stray VMs with `pgrep -af qemu-system`. |
| Smoke test "timed out" waiting for SSH | Image may not boot, or is slow under TCG. Re-run with `KEEP=1` and read the serial log it points to; raise `BOOT_WAIT`. |
| Build hangs right after boot | The autoinstall HTTP handoff failed — the VM couldn't reach Packer's web server. Watch `templates/qemu/serial.log`. |
| Build wedges mid-install; `serial.log` shows `Oops`/`end trace` in `ovl_iterate_merged` / `rsync ... irqs disabled` | Intermittent kernel oops in the installer's overlay/tmpfs during image extract (a memory-pressure crash, not a config bug). Give the installer VM more RAM — the default `qemu_memory` is now 8192 for this reason; if you lowered it, raise it back. Then rebuild. |
| `kvm-ok` says KVM cannot be used | Virtualization disabled in BIOS/UEFI, or you're already inside a VM without nested virt. Builds/tests still run under slow TCG emulation. |
| `Permission denied` on `/dev/kvm` | Add yourself to the `kvm` group (`sudo usermod -aG kvm "$USER"`) and log out/in. |
| SSH host-key warnings on repeat runs | Expected — each boot regenerates keys. The script already disables host-key checking; for manual `ssh` add `-o StrictHostKeyChecking=no`. |

---

## Quick start

```sh
# Build
cd templates/qemu && packer init main.pkr.hcl && packer build . && cd ../..

# Test
./scripts/smoke-test-qcow2
```

See [README.md](README.md) for the full ESXi and QEMU reference, and
[CLAUDE.md](CLAUDE.md) for the architecture notes.
