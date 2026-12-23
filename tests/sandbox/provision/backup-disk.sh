#!/usr/bin/env bash
# Guest step, as root: format and mount the dedicated backup disk on
# /srv/lifewatch-backups, like production's separate backup volume. Idempotent.
# Incus names the disk by its device name: serial "incus_backups".
set -euo pipefail
: "${LW_BACKUP_DEV:=/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_incus_backups}"
: "${LW_BACKUP_MNT:=/srv/lifewatch-backups}"
mountpoint -q "${LW_BACKUP_MNT}" && exit 0
if [[ ! -b "${LW_BACKUP_DEV}" ]]; then
  echo "backup disk ${LW_BACKUP_DEV} not found; disks seen by the guest:" >&2
  ls -l /dev/disk/by-id/ >&2 || true
  exit 1
fi
blkid "${LW_BACKUP_DEV}" >/dev/null || mkfs.ext4 -q -L lw-backups "${LW_BACKUP_DEV}"
mkdir -p "${LW_BACKUP_MNT}"
grep -q 'LABEL=lw-backups' /etc/fstab || echo "LABEL=lw-backups ${LW_BACKUP_MNT} ext4 defaults,nofail 0 2" >>/etc/fstab
mount "${LW_BACKUP_MNT}"
chmod 0700 "${LW_BACKUP_MNT}"
