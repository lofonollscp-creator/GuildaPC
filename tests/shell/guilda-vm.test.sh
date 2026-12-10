#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Tests for tools/vm/qemu/guilda-vm.sh. QEMU, qemu-img and swtpm are replaced by stubs that
# record their arguments, so the full lifecycle runs anywhere without KVM.

set -Eeuo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
SUT="${REPO_ROOT}/tools/vm/qemu/guilda-vm.sh"
WORK="$(mktemp -d)"
trap 'rm -rf -- "${WORK}"' EXIT

PASS=0
FAIL=0
STUB_BIN="${WORK}/bin"
export STUB_LOG="${WORK}/calls.log"
export GUILDA_VM_ROOT="${WORK}/vms"
mkdir -p "${STUB_BIN}" "${GUILDA_VM_ROOT}"

# --- stubs -------------------------------------------------------------------------------------
cat > "${STUB_BIN}/qemu-img" <<'EOF'
#!/usr/bin/env bash
echo "qemu-img $*" >> "${STUB_LOG}"
state() { echo "${@: -1}.snapshots"; }
case "$1" in
  create) touch "${@: -2:1}" ;;
  snapshot)
    f="$(state "$@")"; touch "$f"
    case "$2" in
      -l) echo "Snapshot list:"; echo "ID TAG VM-SIZE DATE VM-CLOCK ICOUNT"; n=1
          while read -r t; do echo "$n $t 0 B 2026-12-10 00:00:00 0000:00:00.000 0"; n=$((n+1)); done < "$f" ;;
      -c) echo "$3" >> "$f" ;;
      -d) grep -vx "$3" "$f" > "$f.tmp" || true; mv "$f.tmp" "$f" ;;
      -a) grep -qx "$3" "$f" || { echo "no snapshot $3" >&2; exit 1; } ;;
    esac ;;
esac
EOF
cat > "${STUB_BIN}/qemu-system-x86_64" <<'EOF'
#!/usr/bin/env bash
printf 'qemu-system-x86_64' >> "${STUB_LOG}"; printf ' %s' "$@" >> "${STUB_LOG}"; echo >> "${STUB_LOG}"
EOF
cat > "${STUB_BIN}/swtpm" <<'EOF'
#!/usr/bin/env bash
echo "swtpm $*" >> "${STUB_LOG}"
for a in "$@"; do case "$a" in file=*.pid) echo 999999 > "${a#file=}" ;; esac; done
EOF
chmod +x "${STUB_BIN}"/*
export PATH="${STUB_BIN}:${PATH}"

OVMF_CODE="${WORK}/OVMF_CODE.secboot.fd"; echo code > "${OVMF_CODE}"
OVMF_VARS="${WORK}/OVMF_VARS.ms.fd"; echo vars > "${OVMF_VARS}"
export GUILDA_OVMF_CODE="${OVMF_CODE}" GUILDA_OVMF_VARS="${OVMF_VARS}"
ISO="${WORK}/Win11.iso"; echo "fake iso" > "${ISO}"
ISO_SHA="$(sha256sum "${ISO}" | awk '{print $1}')"
VM="${GUILDA_VM_ROOT}/w0"

# --- helpers -----------------------------------------------------------------------------------
ok() { PASS=$((PASS + 1)); printf '  [+] %s\n' "$1"; }
ko() { FAIL=$((FAIL + 1)); printf '  [-] %s\n' "$1"; }
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else ko "$d"; fi; }
check_fails() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ko "$d"; else ok "$d"; fi; }
sut() { "${SUT}" "$@"; }
last_qemu() { grep '^qemu-system-x86_64' "${STUB_LOG}" | tail -1; }

echo "guilda-vm.sh tests"

# --- create ------------------------------------------------------------------------------------
check_fails "rejects an invalid name" sut create --name '../evil' --iso "${ISO}" --sha256 "${ISO_SHA}"
check_fails "requires a hash, manifest or explicit skip" sut create --name w0 --iso "${ISO}" --manifest "${WORK}/nope.json"
check_fails "rejects a wrong hash" sut create --name w0 --iso "${ISO}" --sha256 "$(printf '0%.0s' {1..64})"
check "wrong hash leaves no VM directory" test ! -e "${VM}"
check_fails "rejects a malformed hash" sut create --name w0 --iso "${ISO}" --sha256 abc
check_fails "enforces the 4 GB RAM minimum" sut create --name w0 --iso "${ISO}" --sha256 "${ISO_SHA}" --mem-gb 2
check_fails "rejects a hash missing from the manifest" sut create --name w0 --iso "${ISO}"

sut create --name w0 --iso "${ISO}" --sha256 "${ISO_SHA}" --dry-run >/dev/null 2>&1
check "--dry-run creates nothing" test ! -e "${VM}"

check "creates with the right hash" sut create --name w0 --iso "${ISO}" --sha256 "${ISO_SHA^^}"
check "disk created" test -f "${VM}/disk.qcow2"
check "UEFI vars copied from the template" cmp -s "${VM}/OVMF_VARS.fd" "${OVMF_VARS}"
check "marker written" test -f "${VM}/.guilda-test-vm"
check "conf records the ISO" grep -qx "ISO=${ISO}" "${VM}/vm.conf"
check "conf records the verified hash" grep -qx "ISO_SHA256=${ISO_SHA}" "${VM}/vm.conf"
check_fails "refuses to overwrite an existing VM" sut create --name w0 --iso "${ISO}" --sha256 "${ISO_SHA}"

# --- start -------------------------------------------------------------------------------------
check "starts" sut start --name w0
check "swtpm runs as TPM 2.0" grep -q '^swtpm socket --tpm2' "${STUB_LOG}"
check "qemu gets a TPM device" bash -c "grep '^qemu-system' '${STUB_LOG}' | tail -1 | grep -q 'tpm-tis,tpmdev=tpm0'"
check "qemu runs Secure Boot firmware (secure pflash + SMM)" bash -c "grep '^qemu-system' '${STUB_LOG}' | tail -1 | grep -q 'property=secure,value=on' && grep '^qemu-system' '${STUB_LOG}' | tail -1 | grep -q 'smm=on'"
check "qemu attaches the installation ISO" bash -c "grep '^qemu-system' '${STUB_LOG}' | tail -1 | grep -q 'file=${ISO},media=cdrom'"
check "disk boots before the CD" bash -c "grep '^qemu-system' '${STUB_LOG}' | tail -1 | grep -q 'bus=ahci.0,bootindex=0'"
check "swtpm pid file cleaned up" test ! -e "${VM}/swtpm.pid"
sut start --name w0 --headless --vnc 3 >/dev/null 2>&1
check "headless uses VNC on localhost" bash -c "grep '^qemu-system' '${STUB_LOG}' | tail -1 | grep -q -- '-vnc 127.0.0.1:3'"

# --- baseline / restore ------------------------------------------------------------------------
echo $$ > "${VM}/qemu.pid"
check_fails "baseline refuses while the VM runs" sut baseline --name w0
rm -f "${VM}/qemu.pid"

echo "tpm-v1" > "${VM}/tpm/tpm2-00.permall"
check "saves the baseline" sut baseline --name w0
check "qcow2 snapshot created" grep -q 'snapshot -c guilda-clean' "${STUB_LOG}"
check "TPM state copied to baseline" grep -qx tpm-v1 "${VM}/baseline/tpm/tpm2-00.permall"
check "UEFI vars copied to baseline" test -f "${VM}/baseline/OVMF_VARS.fd"
check "ISO detached after baseline" grep -qx 'ISO=' "${VM}/vm.conf"
check "other settings survive the conf rewrite" grep -qx "ISO_SHA256=${ISO_SHA}" "${VM}/vm.conf"
check_fails "refuses to overwrite the baseline without --force" sut baseline --name w0
check "replaces the baseline with --force" sut baseline --name w0 --force

sut start --name w0 >/dev/null 2>&1
check "start after baseline boots without the ISO" bash -c "! (grep '^qemu-system' '${STUB_LOG}' | tail -1 | grep -q 'media=cdrom')"

echo "tpm-dirty" > "${VM}/tpm/tpm2-00.permall"
echo "vars-dirty" > "${VM}/OVMF_VARS.fd"
check "restores the baseline" sut restore --name w0
check "qcow2 snapshot applied" grep -q 'snapshot -a guilda-clean' "${STUB_LOG}"
check "TPM state restored" grep -qx tpm-v1 "${VM}/tpm/tpm2-00.permall"
check "UEFI vars restored" bash -c "! grep -q vars-dirty '${VM}/OVMF_VARS.fd'"

check "status works" sut status --name w0

# --- remove ------------------------------------------------------------------------------------
mkdir -p "${GUILDA_VM_ROOT}/foreign"
check_fails "refuses to touch a directory it did not create" sut remove --name foreign --yes
check "foreign directory untouched" test -d "${GUILDA_VM_ROOT}/foreign"
check_fails "remove requires --yes" sut remove --name w0
check "VM still there without --yes" test -d "${VM}"
check "removes with --yes" sut remove --name w0 --yes
check "VM directory gone" test ! -e "${VM}"

echo "passed: ${PASS}, failed: ${FAIL}"
(( FAIL == 0 ))
