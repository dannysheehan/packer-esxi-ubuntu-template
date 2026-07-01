# Repository Review

Date: 2026-07-01

Scope: quick best-practice review of the Packer, Ubuntu autoinstall, provisioning
script, and repo hygiene. No code changes were made as part of this review.

## Summary

The repo is a solid proof of concept for building an Ubuntu Server template on a
standalone ESXi host. The main gaps are not the ISO choice; the current live
server ISO is appropriate. The improvements are mostly around making the build
more reproducible, making the installed VM safe to clone as a template, and
hardening the autoinstall/provisioning flow so failures are less silent.

## Highest Priority

1. Align Packer credentials with cloud-init credentials.

   `http/ub_2604/user-data` hardcodes the installed user, hostname, and password
   hash, while `templates/ub_2604.pkr.hcl` uses Packer variables for the SSH
   communicator. If `linux_username` or `linux_password` changes, the installed
   OS and Packer SSH settings can drift.

   Suggested fix: render `user-data` from Packer variables using
   `templatefile`/`http_content`, or document clearly that the Packer SSH
   variables must match the static cloud-init identity block.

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

3. Rework autoinstall `late-commands`.

   Canonical's Subiquity autoinstall docs state that `late-commands` run in the
   installer environment, with the installed system mounted at `/target`. Target
   system commands should use `curtin in-target --target=/target -- ...`.

   Current commands such as `systemctl enable ssh` and `systemctl start ssh`
   should be reviewed because they may not be operating against the installed
   target system as intended.

4. Run `update-grub` after editing GRUB defaults.

   `scripts/ubuntu_2604` edits `/etc/default/grub` to add AppArmor and audit
   kernel parameters, but does not run `update-grub`. Without regenerating the
   bootloader config, the setting may not take effect.

## Provisioning Script Suggestions

1. Add strict shell behavior.

   Add `set -euo pipefail` near the top of `scripts/ubuntu_2604` so command
   failures halt the provisioner instead of allowing a partially configured
   template to pass.

2. Reduce repeated password piping to `sudo`.

   The script currently pipes `SSH_PASS` into many separate `sudo -S` commands.
   Prefer one privileged shell block, passwordless sudo for the temporary build
   user, or direct root execution through Packer if acceptable for the lab.

3. Make fstab edits idempotent and mountpoint-aware.

   The current `sed` replacements are broad and can match multiple `/var*`
   mountpoints. Re-running the script can also duplicate options. Prefer
   anchored mountpoint-aware edits or generate the intended fstab entries in a
   controlled way.

4. Avoid hardcoding `ens192`.

   `ens192` is common for VMware vmxnet3, but it is still an assumption. Either
   keep cloud-init's generated network config, discover the primary interface,
   or make the interface name configurable.

5. Gate legacy `ssh-rsa` support.

   Enabling `PubkeyAcceptedKeyTypes +ssh-rsa` is intentionally insecure. If it
   is required for legacy automation, make it an explicit opt-in variable or
   keep it disabled by default.

## Packer Configuration Suggestions

1. Add an explicit `shutdown_command`.

   For template builds, it is better to shut the guest down cleanly before
   conversion instead of relying on implicit behavior.

2. Consider parameterizing common build settings.

   Useful candidates:

   - `http_bind_address`
   - `ssh_timeout`
   - CPU count
   - RAM
   - disk size
   - VM name prefix
   - ISO URL/checksum, if testing daily or point-release media

3. Treat `boot_wait` as a likely flaky point.

   `boot_wait = "5s"` may work locally, but GRUB timing can vary between ESXi
   hosts and ISO revisions. If boot automation fails intermittently, increase
   this first.

4. Commit `.packer.lock.hcl` if generated.

   The plugin is now pinned to `packer-plugin-vsphere` `2.1.2`, which is good.
   A Packer lock file would make plugin resolution more reproducible across
   machines.

## Autoinstall Suggestions

1. Keep the current server ISO.

   `ubuntu-26.04-live-server-amd64.iso` is the correct Subiquity/autoinstall
   server installer image. A netboot tarball or cloud image would require a
   different boot flow.

2. Use `source.id` only if a minimal installed OS is required.

   To install a smaller server profile, keep the same ISO and consider:

   ```yaml
   autoinstall:
     source:
       id: ubuntu-server-minimal
   ```

   Validate the ID against the actual ISO's `casper/install-sources.yaml`,
   because Subiquity source IDs are ISO-specific.

3. Consider moving more final OS configuration into cloud-init `user-data`.

   Some current provisioning tasks may fit better as first-boot cloud-init
   configuration or as target-aware autoinstall `late-commands`, depending on
   whether they must happen before or after first boot.

## Validation Performed

These checks passed during review:

```sh
bash -n scripts/ubuntu_2604
cd templates && packer validate .
```

`shellcheck` was not installed in the local environment, so shell linting was
not run.

