#!/usr/bin/env bash
# Guest step, as root: run the real bootstrap twice; the second run proves it
# is idempotent.
set -euo pipefail
: "${LW_GUEST_REPO:=/srv/lifewatch}"
bash "${LW_GUEST_REPO}/scripts/vm/bootstrap.sh"
bash "${LW_GUEST_REPO}/scripts/vm/bootstrap.sh"
