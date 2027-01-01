#!/usr/bin/env bash
# Local lab: boots a Debian 13 kernel in QEMU and runs repro.sh inside it as uid 1000.
# The VM has no network and no disk. The host is not touched.
#   ./lab/run-vm.sh             # --crash: expect [+] PANIC
#   ./lab/run-vm.sh --control   # same steps without the trigger: expect [-] no panic
#   KERNEL_DEB=/path/linux-image-*.deb ./lab/run-vm.sh    # another Debian kernel
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MODE="${1:---crash}"
case "$MODE" in --check|--control|--crash) ;; *) echo "unknown option $MODE"; exit 2 ;; esac
URL="https://snapshot.debian.org/archive/debian/20261229T000000Z/pool/main/l/linux-signed-amd64/linux-image-6.12.117+deb13-amd64_6.12.117-1_amd64.deb"
SHA=ca712d36790184f6ac125ce2b20ea4e2202ae6bb7817b7de268f1f0115ccda73
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/ipv6-tmpaddr-lab"

for t in qemu-system-x86_64 dpkg-deb gcc python3 curl xz unshare setpriv ip; do
  PATH="$PATH:/usr/sbin:/sbin" command -v "$t" >/dev/null || { echo "missing: $t"; exit 2; }
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [ -z "${KERNEL_DEB:-}" ]; then
  mkdir -p "$CACHE"
  KERNEL_DEB="$CACHE/linux-image.deb"
  echo "$SHA  $KERNEL_DEB" | sha256sum -c --status 2>/dev/null || curl -fL -o "$KERNEL_DEB" "$URL"
  echo "$SHA  $KERNEL_DEB" | sha256sum -c --status || { echo "bad checksum: $KERNEL_DEB"; exit 2; }
fi
dpkg-deb -x "$KERNEL_DEB" "$WORK/deb"
VMLINUZ=$(ls "$WORK"/deb/boot/vmlinuz-*)

# Root file system: a few host binaries with their libraries, veth.ko and repro.sh.
R="$WORK/root"
mkdir -p "$R"/{bin,proc,sys,dev,tmp}
for t in bash sh sleep sync true uname id sed grep mount cat unshare setpriv ip; do
  p=$(PATH="$PATH:/usr/sbin:/sbin" type -P "$t")
  cp -L "$p" "$R/bin/$t"
  { ldd "$p" 2>/dev/null || true; } | grep -o '/[^ ]*' | while read -r l; do
    [ -e "$R$l" ] || { mkdir -p "$R$(dirname "$l")"; cp -L "$l" "$R$l"; }
  done
done
cp "$HERE/../repro.sh" "$R/repro.sh"
VETH=$(find "$WORK/deb" -name 'veth.ko*')
case "$VETH" in *.xz) xz -dc "$VETH" > "$R/veth.ko" ;; *) cp "$VETH" "$R/veth.ko" ;; esac

gcc -static -O1 -x c -o "$R/bin/ins" - <<'C'
#include <fcntl.h>
#include <stdio.h>
#include <sys/syscall.h>
#include <unistd.h>
int main(int c, char **v)
{
	int f = open(v[1], O_RDONLY);
	if (syscall(SYS_finit_module, f, "", 0)) { perror("finit_module"); return 1; }
	return 0;
}
C

cat > "$R/init" <<'I'
#!/bin/bash
export PATH=/bin
mount -t proc p /proc; mount -t sysfs s /sys; mount -t devtmpfs d /dev 2>/dev/null
ins /veth.ko
echo 0 > /proc/sys/kernel/panic_on_oops
mode=$(sed 's/.*mode=\([a-z]*\).*/\1/' /proc/cmdline)
setpriv --reuid 1000 --regid 1000 --clear-groups sh /repro.sh --$mode
echo "[lab] repro.sh exit code: $?"
echo o > /proc/sysrq-trigger; sleep 20
I
chmod +x "$R/init"

python3 -I - "$R" "$WORK/rd.gz" <<'P'
import gzip, os, stat, sys
root, out = sys.argv[1:]
buf, ino = bytearray(), 0
def add(name, mode, data):
    global ino
    ino += 1
    raw = name.encode() + b"\0"
    head = [ino, mode, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(raw), 0]
    for part in (b"070701" + b"".join(b"%08X" % x for x in head) + raw, data):
        buf.extend(part)
        buf.extend(b"\0" * (-len(buf) % 4))
for d, dirs, files in os.walk(root):
    for f in dirs + files:
        p = os.path.join(d, f)
        mode = os.lstat(p).st_mode
        add(os.path.relpath(p, root), mode, open(p, "rb").read() if stat.S_ISREG(mode) else b"")
add("TRAILER!!!", 0, b"")
gzip.open(out, "wb", 1).write(buf)
P

ACCEL=tcg,thread=multi
[ -w /dev/kvm ] && ACCEL=kvm
timeout 180 qemu-system-x86_64 -accel "$ACCEL" -cpu max -m 1024 -smp 2 \
  -kernel "$VMLINUZ" -initrd "$WORK/rd.gz" -append "console=ttyS0 panic=-1 mode=${MODE#--}" \
  -nographic -no-reboot -net none </dev/null 2>&1 | tr -d '\r' > "$WORK/log" || true
sed -n '/\[repro\]/,$p' "$WORK/log"

echo "--------------------"
if grep -q 'deleting the address now' "$WORK/log" && grep -q 'Kernel panic' "$WORK/log"; then
  echo "[+] PANIC: the kernel is vulnerable."
elif grep -q '\[lab\] repro.sh exit code' "$WORK/log"; then
  echo "[-] no panic ($(grep -o 'exit code: [0-9]*' "$WORK/log"))."
else
  echo "[?] the VM did not finish; last lines:"; tail -5 "$WORK/log"; exit 2
fi
