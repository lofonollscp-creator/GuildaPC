#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# guilda-vm.sh — reproducible Windows 11 test VMs on QEMU/KVM (ADR-0006).
#
# Lifecycle: create -> start (install Windows) -> baseline -> restore -> remove
# The VM gets UEFI with Secure Boot (OVMF/edk2), a TPM 2.0 (swtpm), a qcow2 disk on SATA and an
# e1000e NIC, so the stock Windows installer needs no extra drivers.
#
# A "baseline" is an internal qcow2 snapshot PLUS a copy of the UEFI variable store and of the TPM
# state: the disk snapshot alone would not capture them, and BitLocker / Secure Boot depend on them.

# QEMU option values are comma-separated by design (e.g. -device ide-cd,drive=cd0).
# shellcheck disable=SC2054

set -Eeuo pipefail

readonly VERSION="0.1.0"
readonly MARKER=".guilda-test-vm"
readonly BASELINE_SNAPSHOT="guilda-clean"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly DEFAULT_MANIFEST="${SCRIPT_DIR}/../../../builder/manifests/iso-hashes.json"

# Candidate OVMF builds with Secure Boot (CODE) and Microsoft keys pre-enrolled (VARS).
# Order matters: the first existing pair wins. Override with --ovmf-code/--ovmf-vars or
# GUILDA_OVMF_CODE/GUILDA_OVMF_VARS.
readonly OVMF_CANDIDATES=(
  "/usr/share/OVMF/OVMF_CODE_4M.secboot.fd|/usr/share/OVMF/OVMF_VARS_4M.ms.fd"          # Debian/Ubuntu
  "/usr/share/edk2/ovmf/OVMF_CODE.secboot.fd|/usr/share/edk2/ovmf/OVMF_VARS.secboot.fd" # Fedora
  "/usr/share/edk2/x64/OVMF_CODE.secboot.4m.fd|/usr/share/edk2/x64/OVMF_VARS.4m.fd"     # Arch
  "/usr/share/qemu/ovmf-x86_64-ms-4m-code.bin|/usr/share/qemu/ovmf-x86_64-ms-4m-vars.bin" # openSUSE
)

DRY_RUN=0
NAME=""
ISO=""
SHA256=""
MANIFEST="${DEFAULT_MANIFEST}"
SKIP_HASH=0
DISK_GB=80
MEM_GB=8
CPUS=4
VM_ROOT="${GUILDA_VM_ROOT:-${XDG_DATA_HOME:-$HOME/.local/share}/guildaos/vms}"
OVMF_CODE="${GUILDA_OVMF_CODE:-}"
OVMF_VARS="${GUILDA_OVMF_VARS:-}"
VIRTIO_ISO=""
HEADLESS=0
VNC_DISPLAY=1
FORCE=0
YES=0
DETACH_ISO=0

log() { printf '[guilda-vm] %s\n' "$*" >&2; }
warn() { printf '[guilda-vm] WARNING: %s\n' "$*" >&2; }
die() { printf '[guilda-vm] ERROR: %s\n' "$*" >&2; exit 1; }

# Runs a command, or prints it in --dry-run mode.
run() {
  if (( DRY_RUN )); then
    printf '[dry-run]'; printf ' %q' "$@"; printf '\n'
    return 0
  fi
  "$@"
}

usage() {
  cat <<EOF
guilda-vm.sh ${VERSION} — Windows 11 test VMs on QEMU/KVM

Usage: guilda-vm.sh <command> --name NAME [options]

Commands:
  create     Verify the ISO hash and create disk, UEFI vars and TPM state.
  start      Boot the VM (foreground; closes swtpm when QEMU exits).
  baseline   Save the clean baseline (VM must be shut down). Detaches the ISO.
  restore    Revert disk, UEFI vars and TPM to the baseline (VM must be shut down).
  status     Show configuration, running state and snapshots.
  remove     Delete the VM directory (requires --yes).

Options:
  --name NAME            VM name: [A-Za-z0-9][A-Za-z0-9_-]{0,47}
  --iso PATH             Official Windows 11 ISO (create)
  --sha256 HEX           Expected SHA-256 from Microsoft's download page (create)
  --manifest PATH        ISO hash manifest (default: builder/manifests/iso-hashes.json)
  --skip-hash-check      Skip the ISO hash check (experiments only; logged)
  --disk-gb N            Disk size, >= 64 (default 80)
  --mem-gb N             RAM, >= 4 (default 8)
  --cpus N               vCPUs, >= 2 (default 4)
  --vm-root DIR          Where VMs live (default: \$XDG_DATA_HOME/guildaos/vms)
  --ovmf-code PATH       OVMF Secure Boot CODE image
  --ovmf-vars PATH       OVMF VARS template with Microsoft keys enrolled
  --virtio-iso PATH      Attach virtio-win drivers ISO as a second CD (optional)
  --headless             No window; VNC on 127.0.0.1:590N (see --vnc)
  --vnc N                VNC display number for --headless (default 1)
  --detach-iso           start: boot without the installation ISO
  --force                baseline: replace an existing baseline
  --yes                  remove: confirm deletion
  --dry-run              Print the commands instead of running them
  -h, --help             This help
EOF
}

validate_name() {
  [[ -n "${NAME}" ]] || die "--name is required"
  [[ "${NAME}" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$ ]] || die "invalid VM name '${NAME}'"
}

validate_int_min() { # name value min
  [[ "$2" =~ ^[0-9]+$ ]] || die "$1 must be an integer"
  (( $2 >= $3 )) || die "$1 must be >= $3 (Windows 11 minimum)"
}

require_cmds() {
  local missing=()
  for c in "$@"; do command -v "$c" >/dev/null 2>&1 || missing+=("$c"); done
  (( ${#missing[@]} == 0 )) || die "missing commands: ${missing[*]} (install qemu-system-x86, qemu-utils, swtpm, ovmf/edk2-ovmf)"
}

vm_dir() { printf '%s/%s' "${VM_ROOT}" "${NAME}"; }

require_managed_vm() {
  local dir; dir="$(vm_dir)"
  [[ -d "${dir}" ]] || die "VM '${NAME}' does not exist in ${VM_ROOT}"
  [[ -f "${dir}/${MARKER}" ]] || die "${dir} is not a GuildaOS test VM (marker missing); refusing to touch it"
}

load_conf() {
  local conf; conf="$(vm_dir)/vm.conf"
  [[ -f "${conf}" ]] || die "missing ${conf}"
  # vm.conf holds literal KEY=VALUE lines written by this script; it is parsed, never sourced.
  local key value
  CONF_ISO=""; CONF_MEM_GB=""; CONF_CPUS=""; CONF_OVMF_CODE=""; CONF_VIRTIO_ISO=""; CONF_ISO_SHA256=""
  while IFS='=' read -r key value; do
    [[ -z "${key}" || "${key}" == \#* ]] && continue
    case "${key}" in
      ISO|MEM_GB|CPUS|OVMF_CODE|VIRTIO_ISO|ISO_SHA256)
        printf -v "CONF_${key}" '%s' "${value}" ;;
      *) warn "ignoring unknown key '${key}' in vm.conf" ;;
    esac
  done < "${conf}"
}

write_conf() { # iso mem cpus ovmf_code virtio sha
  local conf; conf="$(vm_dir)/vm.conf"
  if (( DRY_RUN )); then log "would write ${conf}"; return 0; fi
  local v
  for v in "$@"; do [[ "${v}" != *$'\n'* ]] || die "configuration values cannot contain newlines"; done
  {
    printf '# Written by guilda-vm.sh %s. Literal KEY=VALUE lines; do not edit by hand.\n' "${VERSION}"
    printf 'ISO=%s\n' "$1"
    printf 'MEM_GB=%s\n' "$2"
    printf 'CPUS=%s\n' "$3"
    printf 'OVMF_CODE=%s\n' "$4"
    printf 'VIRTIO_ISO=%s\n' "$5"
    printf 'ISO_SHA256=%s\n' "$6"
  } > "${conf}"
}

set_conf_iso() { # new iso value (empty = detached)
  load_conf
  write_conf "$1" "${CONF_MEM_GB}" "${CONF_CPUS}" "${CONF_OVMF_CODE}" "${CONF_VIRTIO_ISO}" "${CONF_ISO_SHA256}"
}

is_running() {
  local pidfile; pidfile="$(vm_dir)/qemu.pid"
  [[ -f "${pidfile}" ]] && kill -0 "$(cat "${pidfile}")" 2>/dev/null
}

require_stopped() {
  ! is_running || die "VM '${NAME}' is running. Shut Windows down from inside the guest first."
}

find_ovmf() {
  if [[ -n "${OVMF_CODE}" || -n "${OVMF_VARS}" ]]; then
    [[ -f "${OVMF_CODE}" ]] || die "OVMF CODE not found: ${OVMF_CODE:-<unset>}"
    [[ -f "${OVMF_VARS}" ]] || die "OVMF VARS not found: ${OVMF_VARS:-<unset>}"
    return 0
  fi
  local pair code vars
  for pair in "${OVMF_CANDIDATES[@]}"; do
    code="${pair%%|*}"; vars="${pair##*|}"
    if [[ -f "${code}" && -f "${vars}" ]]; then OVMF_CODE="${code}"; OVMF_VARS="${vars}"; return 0; fi
  done
  die "no Secure Boot OVMF build found; install ovmf (Debian/Ubuntu) or edk2-ovmf (Fedora), or pass --ovmf-code/--ovmf-vars"
}

sha256_of() { sha256sum -- "$1" | awk '{print tolower($1)}'; }

manifest_has_hash() { # manifest hash
  [[ -f "$1" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -e --arg h "$2" '.schemaVersion == 1 and any(.isos[]?; (.sha256 | ascii_downcase) == $h)' "$1" >/dev/null
  else
    grep -qi "\"sha256\"[[:space:]]*:[[:space:]]*\"$2\"" "$1"
  fi
}

verify_iso() {
  [[ -f "${ISO}" ]] || die "ISO not found: ${ISO}"
  if (( SKIP_HASH )); then
    warn "ISO hash check SKIPPED for ${ISO}. Do not promote anything built from it to a physical PC."
    ISO_HASH=""
    return 0
  fi
  if [[ -n "${SHA256}" && ! "${SHA256}" =~ ^[0-9a-fA-F]{64}$ ]]; then die "--sha256 is not a valid SHA-256 digest"; fi
  [[ -n "${SHA256}" || -f "${MANIFEST}" ]] || die "provide --sha256 (from Microsoft's download page) or --manifest, or --skip-hash-check"
  log "computing SHA-256 of ${ISO} (this can take a minute)..."
  ISO_HASH="$(sha256_of "${ISO}")"
  if [[ -n "${SHA256}" ]]; then
    [[ "${ISO_HASH}" == "${SHA256,,}" ]] || die "ISO hash mismatch: expected ${SHA256,,}, got ${ISO_HASH}. Re-download the ISO from Microsoft."
  else
    manifest_has_hash "${MANIFEST}" "${ISO_HASH}" || die "SHA-256 ${ISO_HASH} is not listed in ${MANIFEST}; add the official hash or pass --sha256"
  fi
  log "ISO hash verified: ${ISO_HASH}"
}

cmd_create() {
  validate_name
  [[ -n "${ISO}" ]] || die "--iso is required for create"
  validate_int_min --disk-gb "${DISK_GB}" 64
  validate_int_min --mem-gb "${MEM_GB}" 4
  validate_int_min --cpus "${CPUS}" 2
  require_cmds qemu-img sha256sum
  local dir; dir="$(vm_dir)"
  [[ ! -e "${dir}" ]] || die "${dir} already exists; choose another --name or remove it"
  find_ovmf
  verify_iso
  [[ -z "${VIRTIO_ISO}" || -f "${VIRTIO_ISO}" ]] || die "virtio ISO not found: ${VIRTIO_ISO}"

  local iso_abs; iso_abs="$(realpath -- "${ISO}")"
  local virtio_abs=""; [[ -n "${VIRTIO_ISO}" ]] && virtio_abs="$(realpath -- "${VIRTIO_ISO}")"

  log "creating VM '${NAME}' in ${dir} (${CPUS} vCPU, ${MEM_GB} GB RAM, ${DISK_GB} GB disk)"
  log "OVMF CODE: ${OVMF_CODE}"
  log "OVMF VARS template: ${OVMF_VARS} (must contain the Microsoft 2023 KEK/DB for media released after the 2026 CA transition)"
  run mkdir -p "${dir}/tpm" "${dir}/baseline"
  if ! (( DRY_RUN )); then trap 'rm -rf -- "${dir}"; die "create failed; removed ${dir}"' ERR; fi
  run qemu-img create -q -f qcow2 "${dir}/disk.qcow2" "${DISK_GB}G"
  run cp -- "${OVMF_VARS}" "${dir}/OVMF_VARS.fd"
  write_conf "${iso_abs}" "${MEM_GB}" "${CPUS}" "${OVMF_CODE}" "${virtio_abs}" "${ISO_HASH}"
  run touch "${dir}/${MARKER}"
  trap - ERR
  log "done. Next: guilda-vm.sh start --name ${NAME}; install Windows; shut it down; guilda-vm.sh baseline --name ${NAME}"
}

cmd_start() {
  validate_name
  require_managed_vm
  require_cmds qemu-system-x86_64 swtpm
  require_stopped
  load_conf
  local dir; dir="$(vm_dir)"
  local iso="${CONF_ISO}"
  (( DETACH_ISO )) && iso=""
  [[ -z "${iso}" || -f "${iso}" ]] || die "installation ISO no longer exists: ${iso} (use --detach-iso)"

  local accel="kvm"
  if [[ ! -w /dev/kvm ]]; then
    warn "/dev/kvm not available: falling back to TCG emulation (very slow)"
    accel="tcg"
  fi

  local sock="${dir}/swtpm.sock"
  run swtpm socket --tpm2 --tpmstate "dir=${dir}/tpm" \
    --ctrl "type=unixio,path=${sock}" --daemon --pid "file=${dir}/swtpm.pid" \
    --log "file=${dir}/swtpm.log,level=1"

  local -a args=(
    -name "guilda-${NAME}"
    -machine "q35,smm=on,accel=${accel}"
    -global driver=cfi.pflash01,property=secure,value=on
    -drive "if=pflash,format=raw,unit=0,readonly=on,file=${CONF_OVMF_CODE}"
    -drive "if=pflash,format=raw,unit=1,file=${dir}/OVMF_VARS.fd"
    -m "${CONF_MEM_GB}G" -smp "${CONF_CPUS}"
    -rtc base=localtime
    -chardev "socket,id=chrtpm,path=${sock}"
    -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-tis,tpmdev=tpm0
    -device ahci,id=ahci
    -drive "file=${dir}/disk.qcow2,if=none,id=disk0,format=qcow2,discard=unmap"
    -device ide-hd,drive=disk0,bus=ahci.0,bootindex=0
    -netdev user,id=net0 -device e1000e,netdev=net0
    -device qemu-xhci -device usb-tablet
    -vga std
    -pidfile "${dir}/qemu.pid"
  )
  [[ "${accel}" == "kvm" ]] && args+=(-cpu host)
  if [[ -n "${iso}" ]]; then
    args+=(-drive "file=${iso},media=cdrom,if=none,id=cd0,readonly=on" -device ide-cd,drive=cd0,bus=ahci.1,bootindex=1)
  fi
  if [[ -n "${CONF_VIRTIO_ISO}" ]]; then
    args+=(-drive "file=${CONF_VIRTIO_ISO},media=cdrom,if=none,id=cd1,readonly=on" -device ide-cd,drive=cd1,bus=ahci.2)
  fi
  if (( HEADLESS )); then
    validate_int_min --vnc "${VNC_DISPLAY}" 0
    args+=(-display none -vnc "127.0.0.1:${VNC_DISPLAY}")
    log "headless: connect a VNC viewer to 127.0.0.1:$((5900 + VNC_DISPLAY))"
  fi

  log "starting '${NAME}'${iso:+ with installation ISO} (press a key at 'Press any key to boot from CD' on first install)"
  local rc=0
  run qemu-system-x86_64 "${args[@]}" || rc=$?
  if [[ -f "${dir}/swtpm.pid" ]] && ! (( DRY_RUN )); then
    kill "$(cat "${dir}/swtpm.pid")" 2>/dev/null || true
    rm -f -- "${dir}/swtpm.pid"
  fi
  rm -f -- "${dir}/qemu.pid" 2>/dev/null || true
  return "${rc}"
}

cmd_baseline() {
  validate_name
  require_managed_vm
  require_cmds qemu-img
  require_stopped
  local dir; dir="$(vm_dir)"
  if qemu-img snapshot -l "${dir}/disk.qcow2" 2>/dev/null | awk '{print $2}' | grep -qx "${BASELINE_SNAPSHOT}"; then
    (( FORCE )) || die "baseline already exists for '${NAME}'; use --force to replace it"
    run qemu-img snapshot -d "${BASELINE_SNAPSHOT}" "${dir}/disk.qcow2"
  fi
  run qemu-img snapshot -c "${BASELINE_SNAPSHOT}" "${dir}/disk.qcow2"
  run rm -rf -- "${dir}/baseline/tpm"
  run cp -a -- "${dir}/tpm" "${dir}/baseline/tpm"
  run cp -- "${dir}/OVMF_VARS.fd" "${dir}/baseline/OVMF_VARS.fd"
  if ! (( DRY_RUN )); then set_conf_iso ""; fi
  log "baseline '${BASELINE_SNAPSHOT}' saved for '${NAME}' (disk + UEFI vars + TPM). Installation ISO detached."
}

cmd_restore() {
  validate_name
  require_managed_vm
  require_cmds qemu-img
  require_stopped
  local dir; dir="$(vm_dir)"
  [[ -f "${dir}/baseline/OVMF_VARS.fd" && -d "${dir}/baseline/tpm" ]] || die "no baseline for '${NAME}'; run 'baseline' first"
  run qemu-img snapshot -a "${BASELINE_SNAPSHOT}" "${dir}/disk.qcow2"
  run rm -rf -- "${dir}/tpm"
  run cp -a -- "${dir}/baseline/tpm" "${dir}/tpm"
  run cp -- "${dir}/baseline/OVMF_VARS.fd" "${dir}/OVMF_VARS.fd"
  log "'${NAME}' restored to '${BASELINE_SNAPSHOT}'."
}

cmd_status() {
  validate_name
  require_managed_vm
  load_conf
  local dir; dir="$(vm_dir)"
  printf 'name:       %s\n' "${NAME}"
  printf 'directory:  %s\n' "${dir}"
  printf 'running:    %s\n' "$(is_running && echo yes || echo no)"
  printf 'iso:        %s\n' "${CONF_ISO:-<detached>}"
  printf 'iso sha256: %s\n' "${CONF_ISO_SHA256:-<not verified>}"
  printf 'memory:     %s GB\n' "${CONF_MEM_GB}"
  printf 'cpus:       %s\n' "${CONF_CPUS}"
  printf 'ovmf code:  %s\n' "${CONF_OVMF_CODE}"
  printf 'baseline:   %s\n' "$([[ -f "${dir}/baseline/OVMF_VARS.fd" ]] && echo yes || echo no)"
  if command -v qemu-img >/dev/null 2>&1; then
    printf 'snapshots:\n'; qemu-img snapshot -l "${dir}/disk.qcow2" || true
  fi
}

cmd_remove() {
  validate_name
  require_managed_vm
  require_stopped
  (( YES )) || die "this deletes $(vm_dir) and all its snapshots; re-run with --yes"
  run rm -rf -- "$(vm_dir)"
  log "VM '${NAME}' removed."
}

main() {
  (( $# > 0 )) || { usage; exit 2; }
  local cmd="$1"; shift
  case "${cmd}" in -h|--help|help) usage; exit 0 ;; esac
  while (( $# > 0 )); do
    case "$1" in
      --name) NAME="${2:?}"; shift 2 ;;
      --iso) ISO="${2:?}"; shift 2 ;;
      --sha256) SHA256="${2:?}"; shift 2 ;;
      --manifest) MANIFEST="${2:?}"; shift 2 ;;
      --skip-hash-check) SKIP_HASH=1; shift ;;
      --disk-gb) DISK_GB="${2:?}"; shift 2 ;;
      --mem-gb) MEM_GB="${2:?}"; shift 2 ;;
      --cpus) CPUS="${2:?}"; shift 2 ;;
      --vm-root) VM_ROOT="${2:?}"; shift 2 ;;
      --ovmf-code) OVMF_CODE="${2:?}"; shift 2 ;;
      --ovmf-vars) OVMF_VARS="${2:?}"; shift 2 ;;
      --virtio-iso) VIRTIO_ISO="${2:?}"; shift 2 ;;
      --headless) HEADLESS=1; shift ;;
      --vnc) VNC_DISPLAY="${2:?}"; shift 2 ;;
      --detach-iso) DETACH_ISO=1; shift ;;
      --force) FORCE=1; shift ;;
      --yes) YES=1; shift ;;
      --dry-run) DRY_RUN=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "unknown option: $1 (see --help)" ;;
    esac
  done
  case "${cmd}" in
    create) cmd_create ;;
    start) cmd_start ;;
    baseline) cmd_baseline ;;
    restore) cmd_restore ;;
    status) cmd_status ;;
    remove) cmd_remove ;;
    *) die "unknown command: ${cmd} (see --help)" ;;
  esac
}

main "$@"
