#!/usr/bin/env bats
# tests/sandbox/sandbox.sh: Incus is driven only through its CLI, inside its own
# project, and only an instance tagged user.lifewatch.sandbox=true is ever
# stopped, restored or deleted.

load ../helpers/common

SCRIPT="${BATS_TEST_DIRNAME}/sandbox.sh"

# Fake incus: state lives in files under $SANDBOX/state. A file "instance"
# means the VM exists, "tag" holds its user.lifewatch.sandbox value, "running"
# means it is started; "volume" means the backup volume exists.
fake_incus() {
  mkdir -p "${SANDBOX}/state"
  stub incus '
S="$SANDBOX/state"
[[ "$1" == --project ]] && shift 2
[[ -p /dev/stdin ]] && cat >/dev/null
case "$1 $2" in
  "info ") exit 0 ;;
  "info "*) [[ -e $S/instance ]] ;;
  "config get") [[ -e $S/instance ]] && cat "$S/tag" 2>/dev/null ;;
  "list "*) [[ -e $S/running ]] && echo RUNNING || echo STOPPED ;;
  "init "*) touch "$S/instance"; echo true >"$S/tag" ;;
  "start "*) touch "$S/running" ;;
  "stop "*) rm -f "$S/running" ;;
  "delete "*) rm -f "$S/instance" "$S/running" "$S/tag" ;;
  "storage volume")
    case "$3" in
      create) touch "$S/volume" ;;
      show) [[ -e $S/volume ]] ;;
      delete) rm -f "$S/volume" ;;
    esac ;;
  "exec "*) [[ -e $S/running ]] ;;
  *) exit 0 ;;
esac'
}

setup() {
  setup_sandbox
  fake_incus
  stub sleep ''
  export LW_SANDBOX_WAIT=10
}

@test "check explains how to install Incus when it is missing" {
  INCUS=no-such-incus run bash "${SCRIPT}" check
  assert_failure
  assert_output_contains "apt install incus"
  assert_output_contains "incus-admin"
}

@test "up builds the VM in its own project, provisions it and snapshots VM and backup disk" {
  run bash "${SCRIPT}" up
  assert_status 0
  called incus "--project lifewatch-sandbox init images:ubuntu/24.04/cloud lifewatch-ci --vm --profile lifewatch-sandbox -c user.lifewatch.sandbox=true"
  called incus "storage volume create default lifewatch-ci-backups --type=block size=8GiB"
  called incus "config device add lifewatch-ci backups disk pool=default source=lifewatch-ci-backups"
  called incus "exec lifewatch-ci --mode=non-interactive -- cloud-init status --wait"
  called incus "exec .* bash /srv/lifewatch/tests/sandbox/provision/backup-disk.sh"
  called incus "exec .* bash /srv/lifewatch/tests/sandbox/provision/bootstrap.sh"
  called incus "snapshot create lifewatch-ci clean"
  called incus "storage volume snapshot create default lifewatch-ci-backups clean"
  # bootstrap runs before the snapshot, so "clean" is a bootstrapped VM
  [[ $(grep -n 'bootstrap.sh' "${STUB_LOG}" | head -1 | cut -d: -f1) -lt $(grep -n 'snapshot create lifewatch-ci clean' "${STUB_LOG}" | cut -d: -f1) ]]
}

@test "up refuses to reuse an existing instance" {
  touch "${SANDBOX}/state/instance"
  run bash "${SCRIPT}" up
  assert_failure
  assert_output_contains "already exists"
  refute called incus " init "
}

@test "test copies the checkout in and runs the repository checks" {
  touch "${SANDBOX}/state/instance" "${SANDBOX}/state/running"
  echo true >"${SANDBOX}/state/tag"
  run bash "${SCRIPT}" test
  assert_status 0
  called incus "exec .* tar -C /srv/lifewatch -xf -"
  called incus "exec .* bash /srv/lifewatch/tests/sandbox/provision/test.sh"
}

@test "restore rolls back both the VM and its backup disk" {
  touch "${SANDBOX}/state/instance" "${SANDBOX}/state/running"
  echo true >"${SANDBOX}/state/tag"
  run bash "${SCRIPT}" restore
  assert_status 0
  called incus "stop lifewatch-ci --force"
  called incus "snapshot restore lifewatch-ci clean"
  called incus "storage volume snapshot restore default lifewatch-ci-backups clean"
  called incus "start lifewatch-ci"
}

@test "an instance without the sandbox tag is never stopped, restored or deleted" {
  touch "${SANDBOX}/state/instance" "${SANDBOX}/state/running"
  for cmd in restore down rebuild test; do
    run bash "${SCRIPT}" "${cmd}"
    assert_failure
    assert_output_contains "not created by this script"
  done
  refute called incus " (stop|delete|snapshot restore) "
}

@test "down deletes the VM and its backup volume, and is a no-op when there is none" {
  touch "${SANDBOX}/state/instance" "${SANDBOX}/state/volume"
  echo true >"${SANDBOX}/state/tag"
  run bash "${SCRIPT}" down
  assert_status 0
  called incus "delete lifewatch-ci --force"
  called incus "storage volume delete default lifewatch-ci-backups"
  : >"${STUB_LOG}"
  run bash "${SCRIPT}" down
  assert_status 0
  assert_output_contains "nothing to delete"
  refute called incus " delete "
}
