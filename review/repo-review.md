# Repository Review

Date: 2026-07-01
Verified: 2026-07-01 (claims below checked against the working tree; see the
`Verified:` line under each item)

Scope: quick best-practice review of the Packer, Ubuntu autoinstall, provisioning
script, and repo hygiene.

> Note on scope: the original review covered only the standalone-ESXi path. A
> local KVM/QEMU build path (`templates/qemu/`) has since been added. Where a
> finding is already handled differently in the QEMU source, that is called out
> under `Verified:`. No code changes were made as part of this review — only
> this document was updated to record verification.

Verification legend:

- **Confirmed** — reproduced against current files; the finding is accurate.
- **Confirmed, sharpened** — accurate but understated; corrected below.
- **Already addressed** — no longer applies (or applies only to one build path).
- **Philosophy note** — technically valid but in tension with this repo's stated
  "single-operator local tool" minimalism (see `CLAUDE.md`).

## Summary

The repo is a solid proof of concept for building an Ubuntu Server template on a
standalone ESXi host, with a secondary local KVM/QEMU validation path. The main
gaps are not the ISO choice; the current live server ISO is appropriate. The
improvements cluster into three real correctness issues (fstab edit corruption,
target-unaware `late-commands`, and a missing `update-grub`) plus a set of
hygiene/reproducibility items. The correctness issues are the ones worth fixing
first; several of the "suggestions" are optional polish.

## Highest Priority

1. Align Packer credentials with cloud-init credentials.

   `http/ub_2604/user-data` hardcodes the installed user, hostname, and password
   hash, while `templates/ub_2604.pkr.hcl` uses Packer variables for the SSH
   communicator. If `linux_username` or `linux_password` changes, the installed
   OS and Packer SSH settings can drift.

   Suggested fix: render `user-data` from Packer variables using
   `templatefile`/`http_content`, or document clearly that the Packer SSH
   variables must match the static cloud-init identity block.

   Verified: **Confirmed.** `user-data` sets `username: packer` and a static
   crypt hash; both `ub_2604.pkr.hcl` and `templates/qemu/ub_2604_qemu.pkr.hcl`
   drive SSH from `var.linux_username`/`var.linux_password` (defaults
   `packer`/`packer`). They match today only by coincidence of the defaults —
   the drift risk is real. The QEMU path shares the *same* `user-data`, so any
   rendering-from-variables fix must serve both builds. Worthwhile.

2. Add template cleanup before conversion.

   A reusable Ubuntu VM template should remove or reset identity artifacts before
   `convert_to_template = true`.

   Suggested cleanup items:

   - Remove SSH host keys so clones regenerate unique keys.
   - Run `cloud-init clean`.
   - Reset or truncate `/etc/machine-id` and `/var/lib/dbus/machine-id`.
   - Clean apt caches.
   - Remove installer logs and shell history.
   - Remove temporary provisioning files.

   Verified: **Confirmed.** The ESXi build block has no cleanup step before
   `convert_to_template = true`; clones would share host keys and machine-id.
   Genuine best practice for a template. Implementation note: put this in a
   dedicated final provisioner (or the optional `scripts/ubuntu_2604` path),
   *not* folded into the gated hardening script — the build intentionally keeps
   the bare-pipeline validation and the hardening script as separate phases
   (see `CLAUDE.md`). Worthwhile.

3. Rework autoinstall `late-commands` to be target-aware.

   Canonical's Subiquity autoinstall docs state that `late-commands` run in the
   installer environment, with the installed system mounted at `/target`. Target
   system commands should use `curtin in-target --target=/target -- ...`.

   Verified: **Confirmed, sharpened.** Current `late-commands` are:

   ```yaml
   late-commands:
     - sudo systemctl start open-vm-tools
     - sudo systemctl enable ssh
     - sudo systemctl start ssh
   ```

   These run in the installer environment, so they act on the installer's
   systemd, not the installed target — effectively no-ops for the built VM.
   They are also redundant: `ssh: install-server: true` already enables ssh in
   the target, and installing the `open-vm-tools` package enables its service in
   the target by default. Two options, either is fine:
   - Remove these three lines (rely on `install-server: true` + the package), or
   - If a command genuinely must touch the target, wrap it:
     `curtin in-target --target=/target -- systemctl enable ssh`.
   (The `sudo` prefix is also unnecessary — `late-commands` already run as root.)
   Worthwhile as a correctness/clarity fix.

4. Run `update-grub` after editing GRUB defaults.

   `scripts/ubuntu_2604` edits `/etc/default/grub` to add AppArmor and audit
   kernel parameters, but does not run `update-grub`. Without regenerating the
   bootloader config, the setting may not take effect.

   Verified: **Confirmed.** `scripts/ubuntu_2604:26` rewrites
   `GRUB_CMDLINE_LINUX_DEFAULT` but nothing regenerates `grub.cfg`. On Ubuntu the
   kernel params will not apply until `update-grub` runs (and a reboot follows).
   Real bug in the hardening path. Worthwhile.

## Provisioning Script Suggestions

1. Add strict shell behavior.

   Add `set -euo pipefail` near the top of `scripts/ubuntu_2604` so command
   failures halt the provisioner instead of allowing a partially configured
   template to pass.

   Verified: **Confirmed, with caveat.** The script has no error handling. Add
   `set -euo pipefail`, but audit the glob removals first — e.g.
   `rm /run/systemd/netif/leases/*` (line 8) and `rm /etc/netplan/50-cloud-init.yaml`
   (line 4) will abort the run under `set -e` if the file/glob is absent. Guard
   those (`rm -f`, existence checks) so strict mode doesn't turn a benign
   "already gone" into a build failure. Worthwhile.

2. Reduce repeated password piping to `sudo`.

   The script currently pipes `SSH_PASS` into many separate `sudo -S` commands.
   Prefer one privileged shell block, passwordless sudo for the temporary build
   user, or direct root execution through Packer if acceptable for the lab.

   Verified: **Confirmed.** ~15 separate `echo "$SSH_PASS" | sudo -S ...` calls.
   A single `sudo -S bash <<'EOF' ... EOF` block (one password read) is cleaner
   and interacts better with `set -e`. Worthwhile polish.

3. Make fstab edits idempotent and mountpoint-aware — this is a bug, not just a
   style issue.

   Verified: **Confirmed, sharpened (actual corruption bug).** Line 18,
   `sed -i "/\/var/s/defaults/nodev,nosuid/" /etc/fstab`, uses an unanchored
   `/var` match, so it also matches `/var/tmp`, `/var/log`, etc. After lines
   15–17 have already rewritten those entries, the `/var/tmp` line still contains
   the substring `defaults` (it reads `defaults,nodev,nosuid,noexec`), so line 18
   re-substitutes it into `nodev,nosuid,nodev,nosuid,noexec` — duplicated,
   corrupted options on the very first run. Re-running the script compounds this
   and also re-appends the `tmpfs /dev/shm` and `tmpfs /tmp` lines (11–12), since
   nothing checks for existing entries. Fix with mountpoint-anchored matches
   (e.g. match the whole mount field, or drive the intended options from the
   storage layout) and make the appends conditional. High value.

4. Avoid hardcoding `ens192`.

   `ens192` is common for VMware vmxnet3, but it is still an assumption. Either
   keep cloud-init's generated network config, discover the primary interface,
   or make the interface name configurable.

   Verified: **Confirmed, and now more relevant.** `scripts/ubuntu_2604:6` writes
   a netplan file pinned to `ens192`. That matches vmxnet3 on ESXi, and the
   script is ESXi-only (the QEMU build installs `qemu-guest-agent` instead and
   never runs this script), so it is not currently wrong for the path that runs
   it. But the QEMU guest uses `virtio-net` (typically `ens3`/`enp0s*`), so if
   this script is ever reused there, the pin breaks. Prefer discovery or a
   variable. Medium value.

5. Gate legacy `ssh-rsa` support.

   Enabling `PubkeyAcceptedKeyTypes +ssh-rsa` is intentionally insecure. If it
   is required for legacy automation, make it an explicit opt-in variable or
   keep it disabled by default.

   Verified: **Confirmed.** `scripts/ubuntu_2604:32` appends it unconditionally.
   Making it opt-in (default off) is the right call. Worthwhile.

## Packer Configuration Suggestions

1. Add an explicit `shutdown_command`.

   For template builds, it is better to shut the guest down cleanly before
   conversion instead of relying on implicit behavior.

   Verified: **Confirmed for ESXi; already addressed for QEMU.**
   `templates/ub_2604.pkr.hcl` has no `shutdown_command`, so the vsphere-iso
   builder falls back to an ACPI/forced power-off before `convert_to_template`.
   The QEMU source already sets a clean
   `echo <pw> | sudo -S shutdown -P now`. Mirror that on the ESXi source.
   Worthwhile.

2. Consider parameterizing common build settings.

   Useful candidates: `http_bind_address`, `ssh_timeout`, CPU count, RAM, disk
   size, VM name prefix, ISO URL/checksum.

   Verified: **Philosophy note.** Disk size is already effectively fixed to the
   CIS layout (documented), and `commit_id` already parameterizes the VM name.
   `CLAUDE.md` explicitly frames this as a single-operator local tool and warns
   against re-adding pipeline machinery "without a reason." Parameterize only the
   settings you actually vary between runs (a good candidate is a shared
   `ssh_timeout`/`boot_wait`); resist blanket variable-ization that just adds
   surface area. Low priority.

3. Treat `boot_wait` as a likely flaky point.

   Verified: **Confirmed.** ESXi source uses `boot_wait = "5s"`; the QEMU source
   already bumped this to `"10s"`. If ESXi boot automation is ever intermittent,
   raise the ESXi value to match. Cheap, worthwhile note.

4. Commit `.packer.lock.hcl` if generated.

   Verified: **Confirmed.** No `.packer.lock.hcl` exists in the tree. The
   vsphere plugin is pinned to `= 2.1.2` and the qemu plugin to `= 1.1.5` in the
   `required_plugins` blocks, so version drift is already constrained; a
   committed lock file additionally pins the plugin *binary hashes* for fully
   reproducible `packer init`. Worthwhile, low effort.

## Autoinstall Suggestions

1. Keep the current server ISO.

   `ubuntu-26.04-live-server-amd64.iso` is the correct Subiquity/autoinstall
   server installer image. Verified: **Confirmed**, no action.

2. Use `source.id` only if a minimal installed OS is required.

   To install a smaller server profile, keep the same ISO and consider
   `autoinstall.source.id: ubuntu-server-minimal`. Validate the ID against the
   ISO's `casper/install-sources.yaml`, since IDs are ISO-specific.
   Verified: informational/optional; not a defect.

3. Consider moving more final OS configuration into cloud-init `user-data`.

   Verified: informational. This overlaps with items #3 and #4 above — the
   cleanest long-term shape is target-aware `late-commands` plus first-boot
   cloud-init, rather than a broad post-install shell script. Optional direction,
   not a required fix.

## Validation Performed

These checks passed during review:

```sh
bash -n scripts/ubuntu_2604
cd templates && packer validate .            # ESXi (needs esxi_* vars)
cd templates/qemu && packer validate -syntax-only .   # QEMU
```

`shellcheck` was not installed in the local environment, so shell linting was
not run. Per `CLAUDE.md`, `scripts/ubuntu_2604` should stay shellcheck-clean —
run `shellcheck scripts/ubuntu_2604` before landing any script change (the
fstab/`set -e` fixes above should be shellcheck-verified).
