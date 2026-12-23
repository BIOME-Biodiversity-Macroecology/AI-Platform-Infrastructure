# ADR-016: Disposable Test VM with Incus Instead of Vagrant

**Status:** Proposed 2026-12-23. Replaces the Vagrant VM of `make vm-test` only after the acceptance below has passed; until then both exist.

## Context

Level 2 of the laptop lab ([LAB.md](../operations/LAB.md)) boots a throwaway Ubuntu 24.04 VM with `vagrant-libvirt` to run `bootstrap.sh` twice and `make lint test integration` against a real Docker daemon. Three problems:

- Vagrant moved from MPL-2.0 to the BUSL licence in 2023. Debian 13 ships only the last free release (2.3.7) and does not plan to package newer ones ([Debian bug 1049999](https://lists.debian.org/debian-ruby/2025/04/msg00029.html)). Debian also reports that its boxes are no longer refreshed ([debian-cloud](https://lists.debian.org/debian-cloud/2025/08/msg00019.html)).
- The pending upgrades (Open WebUI 0.14 with a database migration, vLLM 0.35, NVIDIA driver 580.196.11) need repeated runs from a known state: snapshot and restore, and a rebuild from scratch. The Vagrantfile offers only a rebuild.
- The maintainer prefers an established community tool to scripts of our own.

Tools compared (December 2026): Incus, kcli, OpenTofu with the libvirt provider, a `virt-install` wrapper of our own, Lima, Ansible `community.libvirt` with Molecule, uvtool. The comparison is in the sandbox proposal kept with the project's planning notes.

## Decision

Use **Incus** (Apache-2.0) for the disposable test VM: `tests/sandbox/sandbox.sh` and `make sandbox-*`.

- Incus is packaged as an LTS in Debian 13 (6.0 LTS; 7.0 LTS, supported to June 2031, in backports) and is maintained by the Linux Containers project, not one person.
- Snapshot and restore, rebuild, cloud-init and PCI/GPU passthrough are Incus commands, so the repository keeps a profile, a cloud-init block and a thin wrapper, not a VM manager.
- Everything lives in its own Incus project (`lifewatch-sandbox`), and the wrapper only stops, restores or deletes an instance tagged `user.lifewatch.sandbox=true`. Other VMs on the host, including libvirt ones, are never touched.
- The guest steps (backup disk, bootstrap twice, tests) are plain scripts in `tests/sandbox/provision/`, independent of the VM tool.
- Secure Boot is off in the VM, as it was with Vagrant (BIOS), because `bootstrap.sh` builds the unsigned NVIDIA DKMS module.

## Acceptance (before the Vagrantfile is removed)

On the maintainer's machine, recorded in PLAN.md:

1. `make sandbox-up` then `make sandbox-test`: the same checks as `make vm-test` pass (bootstrap twice, `make lint test integration` with backups on the dedicated disk).
2. `make sandbox-restore` then `make sandbox-test` passes again from the snapshot.
3. `make sandbox-rebuild` then `make sandbox-test` passes from scratch.

Then `tests/vagrant/`, the `vm-test` and `vm-destroy` targets and the Vagrant lines of LAB.md and AGENTS.md go, in a separate PR.

## Consequences

- The Ubuntu image comes from the Linux Containers image server (`images:ubuntu/24.04/cloud`, built from the Ubuntu archive), not Canonical's own cloud image. Builds are daily and old ones expire, so the image cannot be pinned for long; `up` prints the fingerprint it used.
- Membership of `incus-admin` is root-equivalent, as membership of `libvirt` is.
- Incus runs QEMU itself and does not use libvirt. Both can be installed on the same host.
- A VM without a passed-through GPU still cannot prove the NVIDIA driver or vLLM on CUDA. GPU passthrough is possible with Incus but needs a GPU the host can give up (not the one driving its display); it is not part of this ADR.
