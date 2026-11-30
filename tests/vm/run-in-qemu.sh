#!/usr/bin/env bash
# Runs tests/vm/usbip-loopback.sh for real in a throwaway Debian 13 VM, with one command from the repo root:
#   bash tests/vm/run-in-qemu.sh
# Needs on the host: Linux x86_64 with KVM (/dev/kvm), qemu-system-x86_64 (or Proxmox's kvm), qemu-img, curl,
# sha512sum, ssh, ssh-keygen, tar, ss (iproute2), and one of genisoimage, mkisofs, xorriso or cloud-localds
# (or mkfs.vfat plus mcopy from mtools) for the cloud-init seed. The guest needs internet access (apt, PowerShell).
# What it does: downloads the Debian 13 "generic" cloud image (the "genericcloud" kernel has no USB or usbip
# modules) into a cache folder and checks it against the published SHA512SUMS, boots a copy-on-write overlay of
# it headless (2 cores, 2 GB, KVM, user-mode network with ssh on a free local port, an xHCI controller with a
# usb-tablet so the tablet is bus 1-1 in the guest), installs the packages the test needs, copies the working
# tree in (tar, so uncommitted changes are tested too), runs scripts/ensure-tools.sh and the test as root, prints
# the output and exits with the test's exit code. The VM, the overlay, the seed and the ssh key are always removed.
# Settings (all optional): S1_VM_CACHE (image cache folder, default ~/.cache/bambu-s1-link/vm), QEMU (binary),
# S1_VM_BOOT_TIMEOUT (seconds to wait for ssh, default 300), S1_VM_TEST_TIMEOUT (seconds for the test, default 900).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

IMG_BASE=https://cloud.debian.org/images/cloud/trixie/latest
IMG_NAME=debian-13-generic-amd64.qcow2
CACHE="${S1_VM_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/bambu-s1-link/vm}"
BOOT_TIMEOUT="${S1_VM_BOOT_TIMEOUT:-300}"
TEST_TIMEOUT="${S1_VM_TEST_TIMEOUT:-900}"
VM_USER=tester

log() { printf '[run-in-qemu] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 2; }

QEMU="${QEMU:-}"
if [ -z "$QEMU" ]; then
  for q in qemu-system-x86_64 kvm; do
    if command -v "$q" >/dev/null 2>&1; then QEMU="$q"; break; fi
  done
fi
[ -n "$QEMU" ] || die "qemu-system-x86_64 not found (set QEMU=/path/to/qemu)"
for t in qemu-img curl sha512sum ssh ssh-keygen tar ss; do
  command -v "$t" >/dev/null 2>&1 || die "$t not found"
done
if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then die "/dev/kvm is missing or not usable by this user"; fi

# 1. Image, cached and checked against the published SHA512SUMS.
mkdir -p "$CACHE"
sums="$(curl -fsSL --retry 3 --max-time 60 "$IMG_BASE/SHA512SUMS")" || die "could not download SHA512SUMS"
want="$(printf '%s\n' "$sums" | awk -v f="$IMG_NAME" '$2 == f { print $1 }')"
[ -n "$want" ] || die "$IMG_NAME is not listed in SHA512SUMS"
img="$CACHE/$IMG_NAME"
if [ -f "$img" ] && echo "$want  $img" | sha512sum -c --status; then
  log "Image in cache is current: $img"
else
  log "Downloading $IMG_BASE/$IMG_NAME"
  curl -fsSL --retry 3 --max-time 1800 -o "$img.part" "$IMG_BASE/$IMG_NAME" || die "image download failed"
  if ! echo "$want  $img.part" | sha512sum -c --status; then
    rm -f "$img.part"
    die "checksum mismatch for $IMG_NAME"
  fi
  mv "$img.part" "$img"
fi

# 2. Throwaway work folder: overlay disk, ssh key, cloud-init seed. Removed in the trap.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/s1vm.XXXXXX")"
QEMU_PID=""
PORT=""
SSH_OPTS=()
# shellcheck disable=SC2317  # called from the EXIT trap
cleanup() {
  local rc=$?
  if [ -n "$QEMU_PID" ] && kill -0 "$QEMU_PID" 2>/dev/null; then
    log "Shutting the VM down"
    timeout 20 ssh "${SSH_OPTS[@]}" "$VM_USER@127.0.0.1" 'sudo systemctl poweroff' >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do kill -0 "$QEMU_PID" 2>/dev/null || break; sleep 1; done
    kill "$QEMU_PID" 2>/dev/null || true
    sleep 1
    kill -KILL "$QEMU_PID" 2>/dev/null || true
  fi
  rm -rf "$WORK"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

qemu-img create -q -f qcow2 -b "$img" -F qcow2 "$WORK/disk.qcow2" 8G
ssh-keygen -q -t ed25519 -N '' -C s1vm -f "$WORK/key"

mkdir "$WORK/seed"
cat > "$WORK/seed/meta-data" <<EOF
instance-id: s1vm-$$
local-hostname: s1vm
EOF
cat > "$WORK/seed/user-data" <<EOF
#cloud-config
users:
  - name: $VM_USER
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - $(cat "$WORK/key.pub")
ssh_pwauth: false
package_update: false
EOF
seed="$WORK/seed.img"
if command -v cloud-localds >/dev/null 2>&1; then
  cloud-localds "$seed" "$WORK/seed/user-data" "$WORK/seed/meta-data"
elif command -v genisoimage >/dev/null 2>&1; then
  genisoimage -quiet -output "$seed" -volid cidata -joliet -rock "$WORK/seed/user-data" "$WORK/seed/meta-data"
elif command -v mkisofs >/dev/null 2>&1; then
  mkisofs -quiet -output "$seed" -volid cidata -joliet -rock "$WORK/seed/user-data" "$WORK/seed/meta-data"
elif command -v xorriso >/dev/null 2>&1; then
  xorriso -as mkisofs -quiet -output "$seed" -volid cidata -joliet -rock "$WORK/seed/user-data" "$WORK/seed/meta-data"
elif command -v mkfs.vfat >/dev/null 2>&1 && command -v mcopy >/dev/null 2>&1; then
  truncate -s 2M "$seed"
  mkfs.vfat -n CIDATA "$seed" >/dev/null
  mcopy -i "$seed" "$WORK/seed/user-data" "$WORK/seed/meta-data" ::
else
  die "no tool to build the cloud-init seed (install genisoimage, xorriso, cloud-image-utils or mtools)"
fi

# 3. A free local port for ssh.
for _ in $(seq 1 50); do
  p=$(( 20000 + RANDOM % 40000 ))
  if [ -z "$(ss -Htln "sport = :$p")" ]; then PORT=$p; break; fi
done
[ -n "$PORT" ] || die "no free local port found"
SSH_OPTS=(-i "$WORK/key" -p "$PORT" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
  -o LogLevel=ERROR -o ConnectTimeout=5 -o ServerAliveInterval=10 -o ServerAliveCountMax=6)
# shellcheck disable=SC2029  # the command is meant for the guest, callers quote it
vm() { ssh "${SSH_OPTS[@]}" "$VM_USER@127.0.0.1" "$@"; }

# 4. Boot. xHCI is the only USB controller, so its USB 2 root hub is bus 1 and the tablet on port 1 is 1-1.
log "Booting the VM (ssh on 127.0.0.1:$PORT, serial log in $WORK/serial.log)"
"$QEMU" -name s1vm -machine q35,accel=kvm -cpu host -smp 2 -m 2048 \
  -display none -serial "file:$WORK/serial.log" -daemonize -pidfile "$WORK/qemu.pid" \
  -drive "file=$WORK/disk.qcow2,format=qcow2,if=virtio" \
  -drive "file=$seed,format=raw,if=virtio,readonly=on" \
  -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$PORT-:22" \
  -device qemu-xhci,id=xhci -device usb-tablet,bus=xhci.0,port=1
QEMU_PID="$(cat "$WORK/qemu.pid")"

deadline=$(( $(date +%s) + BOOT_TIMEOUT ))
until vm true 2>/dev/null; do
  if [ "$(date +%s)" -ge "$deadline" ]; then
    log "Last lines of the serial console:"; tail -n 30 "$WORK/serial.log" >&2 || true
    die "no ssh after ${BOOT_TIMEOUT}s"
  fi
  kill -0 "$QEMU_PID" 2>/dev/null || die "QEMU exited during boot"
  sleep 3
done
log "ssh is up"
timeout 300 ssh "${SSH_OPTS[@]}" "$VM_USER@127.0.0.1" 'sudo cloud-init status --wait' >/dev/null 2>&1 || log "cloud-init did not report done (going on)"

# 5. Packages, kernel modules, the working tree, the tools.
log "Installing packages in the guest"
timeout 600 ssh "${SSH_OPTS[@]}" "$VM_USER@127.0.0.1" \
  'sudo env DEBIAN_FRONTEND=noninteractive apt-get -qq update && sudo env DEBIAN_FRONTEND=noninteractive apt-get -qq -y install usbip usbutils curl nftables unzip >/dev/null' \
  || die "apt-get install failed in the guest"
log "Copying the working tree"
tar --exclude=./.git --exclude=./node_modules -cf - . \
  | timeout 120 ssh "${SSH_OPTS[@]}" "$VM_USER@127.0.0.1" 'sudo rm -rf /root/s1repo && sudo mkdir -p /root/s1repo && sudo tar -xf - -C /root/s1repo' \
  || die "copying the working tree failed"
log "Preparing the guest (modules, ensure-tools.sh, pwsh on PATH)"
timeout 600 ssh "${SSH_OPTS[@]}" "$VM_USER@127.0.0.1" 'sudo bash -s' <<'EOF' || die "guest preparation failed"
set -euo pipefail
modprobe usbip-host
modprobe vhci-hcd
cd /root/s1repo
HOME=/root bash scripts/ensure-tools.sh
# shellcheck source=/dev/null
. /root/.cache/bambu-s1-link/tools/env.sh
ln -sf "$S1LINK_PWSH" /usr/local/bin/pwsh
echo "kernel: $(uname -r)"
echo "pwsh: $(pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')"
echo "lsusb -t:"; lsusb -t
echo "usbip list -l:"; usbip list -l
EOF

# 6. The test, as root. Its exit code is ours.
log "Running tests/vm/usbip-loopback.sh"
set +e
timeout "$TEST_TIMEOUT" ssh "${SSH_OPTS[@]}" "$VM_USER@127.0.0.1" \
  'sudo bash -c ". /root/.cache/bambu-s1-link/tools/env.sh && cd /root/s1repo && bash tests/vm/usbip-loopback.sh"'
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  log "Test exit code $rc. Home log and outputs:"
  vm 'sudo bash -s' <<'EOF' || true
for f in /tmp/s1test/home.log /tmp/s1test/home.out /tmp/s1test/laptop1.out /tmp/s1test/laptop2.out; do
  echo "--- $f"; cat "$f" 2>/dev/null
done
EOF
fi
log "Test exit code: $rc"
exit "$rc"
