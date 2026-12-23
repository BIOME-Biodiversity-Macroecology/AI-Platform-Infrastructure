#!/usr/bin/env bash
# Guest step, as root: the repository's own checks against real containers,
# with backups required on the dedicated mount.
set -euo pipefail
: "${LW_GUEST_REPO:=/srv/lifewatch}"
apt-get install -y -q bats make shellcheck yq
cd "${LW_GUEST_REPO}"
git config --global --add safe.directory "${LW_GUEST_REPO}"
export LW_TEST_BACKUP_DIR=/srv/lifewatch-backups
make lint test integration
