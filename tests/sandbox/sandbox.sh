#!/usr/bin/env bash
# Disposable Ubuntu 24.04 VM for tests that need a real OS and a Docker daemon
# but no GPU, run with Incus (Apache-2.0; ADR draft in the sandbox proposal).
#   tests/sandbox/sandbox.sh check    read-only: is Incus usable here?
#   tests/sandbox/sandbox.sh up       create the VM, cloud-init, backup disk,
#                                     bootstrap.sh twice, then snapshot "clean"
#   tests/sandbox/sandbox.sh test     copy this checkout in, run make lint test integration
#   tests/sandbox/sandbox.sh restore  back to the "clean" snapshot (VM and backup disk)
#   tests/sandbox/sandbox.sh rebuild  delete and create again from the image
#   tests/sandbox/sandbox.sh down     delete the VM and its backup disk
#   tests/sandbox/sandbox.sh shell    root shell in the VM
# Everything lives in its own Incus project, and only an instance carrying
# user.lifewatch.sandbox=true is ever stopped, restored or deleted: other
# instances and other VM managers (libvirt) are never touched.
# Env: LW_SANDBOX_NAME, LW_INCUS_PROJECT, LW_INCUS_POOL, LW_INCUS_NETWORK,
#      LW_SANDBOX_IMAGE, LW_SANDBOX_WAIT (seconds), INCUS (the client binary).
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
: "${INCUS:=incus}"
: "${LW_SANDBOX_NAME:=lifewatch-ci}"
: "${LW_INCUS_PROJECT:=lifewatch-sandbox}"
: "${LW_INCUS_POOL:=default}"
: "${LW_INCUS_NETWORK:=incusbr0}"
# Community-built cloud variant (cloud-init, incus-agent); the fingerprint
# actually used is printed by `up`. Daily builds: older ones expire upstream.
: "${LW_SANDBOX_IMAGE:=images:ubuntu/24.04/cloud}"
: "${LW_SANDBOX_WAIT:=600}"
: "${LW_GUEST_REPO:=/srv/lifewatch}"
NAME="${LW_SANDBOX_NAME}"
VOL="${NAME}-backups"
PROFILE=lifewatch-sandbox
SNAP=clean
TAG=user.lifewatch.sandbox

log() { printf '[sandbox] %s\n' "$*" >&2; }
die() { printf '[sandbox] FAIL %s\n' "$*" >&2; exit 1; }
inc() { "${INCUS}" --project "${LW_INCUS_PROJECT}" "$@"; }

exists() { inc info "${NAME}" >/dev/null 2>&1; }
ours() { [[ "$(inc config get "${NAME}" "${TAG}" 2>/dev/null)" == true ]]; }
require_ours() {
  exists || die "no instance ${NAME} in project ${LW_INCUS_PROJECT}; run: $0 up"
  ours || die "instance ${NAME} has no ${TAG}=true: not created by this script, left alone"
}
running() { [[ "$(inc list "${NAME}" --format csv -c s 2>/dev/null)" == RUNNING ]]; }
guest() { inc exec "${NAME}" --mode=non-interactive -- "$@"; }

wait_agent() {
  local waited=0
  until guest true >/dev/null 2>&1; do
    ((waited >= LW_SANDBOX_WAIT)) && die "VM agent not reachable after ${LW_SANDBOX_WAIT}s"
    sleep 5
    waited=$((waited + 5))
  done
}

check() {
  local problems=0
  if ! command -v "${INCUS}" >/dev/null 2>&1; then
    log "✘ ${INCUS} not found. Debian 13: apt install incus (6.0 LTS; 7.0 LTS from trixie-backports), then: sudo adduser \"\$USER\" incus-admin && sudo incus admin init --minimal"
    log "  Bazzite DX: ujust dx-group, then reboot"
    return 1
  fi
  if ! "${INCUS}" info >/dev/null 2>&1; then
    log "✘ the Incus daemon is not reachable: is the service running and are you in the incus-admin group (log out and in after adding)?"
    return 1
  fi
  "${INCUS}" storage show "${LW_INCUS_POOL}" >/dev/null 2>&1 ||
    { log "✘ storage pool ${LW_INCUS_POOL} missing (sudo incus admin init --minimal, or set LW_INCUS_POOL)"; problems=$((problems + 1)); }
  "${INCUS}" network show "${LW_INCUS_NETWORK}" >/dev/null 2>&1 ||
    { log "✘ network ${LW_INCUS_NETWORK} missing (sudo incus admin init --minimal, or set LW_INCUS_NETWORK)"; problems=$((problems + 1)); }
  ((problems == 0)) || return 1
  log "✔ Incus ready (pool ${LW_INCUS_POOL}, network ${LW_INCUS_NETWORK}); the VM needs about 35 GB free in the pool"
}

ensure_project() {
  if ! "${INCUS}" project show "${LW_INCUS_PROJECT}" >/dev/null 2>&1; then
    log "creating Incus project ${LW_INCUS_PROJECT}"
    "${INCUS}" project create "${LW_INCUS_PROJECT}" -c features.images=false -c features.profiles=true
  fi
  inc profile show "${PROFILE}" >/dev/null 2>&1 || inc profile create "${PROFILE}"
  sed -e "s|@POOL@|${LW_INCUS_POOL}|" -e "s|@NETWORK@|${LW_INCUS_NETWORK}|" \
    "${REPO}/tests/sandbox/profile.yaml" | inc profile edit "${PROFILE}"
}

# Mirror this checkout into the guest (like the Vagrant rsync), .git included:
# deploy.sh refuses uncommitted changes, so it needs the repository.
push_repo() {
  log "copying the checkout to ${LW_GUEST_REPO}"
  guest sh -c "rm -rf '${LW_GUEST_REPO}' && mkdir -p '${LW_GUEST_REPO}'"
  tar -C "${REPO}" --exclude=./.serena --exclude=./.codegraph --exclude=./tests/vagrant/.vagrant -cf - . |
    guest tar -C "${LW_GUEST_REPO}" -xf -
}

provision() { guest bash "${LW_GUEST_REPO}/tests/sandbox/provision/$1.sh"; }

up() {
  check
  ensure_project
  exists && die "instance ${NAME} already exists: use '$0 restore', '$0 rebuild' or '$0 down'"
  log "creating VM ${NAME} from ${LW_SANDBOX_IMAGE}"
  inc init "${LW_SANDBOX_IMAGE}" "${NAME}" --vm --profile "${PROFILE}" -c "${TAG}=true"
  log "image fingerprint: $(inc config get "${NAME}" volatile.base_image 2>/dev/null || echo unknown)"
  inc storage volume create "${LW_INCUS_POOL}" "${VOL}" --type=block size=8GiB
  inc config device add "${NAME}" backups disk pool="${LW_INCUS_POOL}" source="${VOL}"
  inc start "${NAME}"
  wait_agent
  log "waiting for cloud-init"
  guest cloud-init status --wait >/dev/null || die "cloud-init failed (incus exec ${NAME} -- cloud-init status --long)"
  push_repo
  provision backup-disk
  log "bootstrap.sh, twice (the second run proves idempotency)"
  provision bootstrap
  log "taking snapshot ${SNAP} of the VM and its backup disk"
  inc stop "${NAME}"
  inc snapshot create "${NAME}" "${SNAP}"
  inc storage volume snapshot create "${LW_INCUS_POOL}" "${VOL}" "${SNAP}"
  inc start "${NAME}"
  wait_agent
  log "ready: $0 test"
}

run_test() {
  require_ours
  running || { inc start "${NAME}"; }
  wait_agent
  push_repo
  provision test
  log "tests passed in ${NAME}"
}

restore() {
  require_ours
  log "restoring ${NAME} and ${VOL} to snapshot ${SNAP}"
  running && inc stop "${NAME}" --force
  inc snapshot restore "${NAME}" "${SNAP}"
  inc storage volume snapshot restore "${LW_INCUS_POOL}" "${VOL}" "${SNAP}"
  inc start "${NAME}"
  wait_agent
}

down() {
  if ! exists; then
    log "no instance ${NAME}: nothing to delete"
  else
    require_ours
    log "deleting ${NAME}"
    inc delete "${NAME}" --force
  fi
  if inc storage volume show "${LW_INCUS_POOL}" "${VOL}" >/dev/null 2>&1; then
    log "deleting volume ${VOL}"
    inc storage volume delete "${LW_INCUS_POOL}" "${VOL}"
  fi
}

case "${1:-}" in
  check) check ;;
  up) up ;;
  test) run_test ;;
  restore) restore ;;
  rebuild) down; up ;;
  down) down ;;
  shell) require_ours; inc exec "${NAME}" -- bash -l ;;
  -h | --help) sed -n '2,17p' "$0" ;;
  *) echo "Usage: $0 {check|up|test|restore|rebuild|down|shell}" >&2; exit 2 ;;
esac
