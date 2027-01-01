#!/bin/sh
# For tests on your own VM only.
#
# Linux IPv6: a temporary address made permanent and kept over a link down is
# removed twice from its list (net/ipv6/addrconf.c). Result: kernel panic.
# Needs an ordinary user, unprivileged user namespaces, iproute2, util-linux.
#
#   sh repro.sh            check the prerequisites only (harmless)
#   sh repro.sh --control  same steps without the trigger (harmless)
#   sh repro.sh --crash    trigger: THE WHOLE VM IS EXPECTED TO STOP
#
# Exit: 0 check/control passed, 1 not reproduced, 2 cannot run, 3 kernel warned/stuck

PATH=$PATH:/usr/sbin:/sbin
say() { echo "[repro] $*"; }
die() { say "CANNOT RUN: $*"; exit 2; }

if [ "$1" != "--inside" ]; then
	mode=${1:---check}
	case $mode in --check|--control|--crash) ;; *) die "unknown option $mode" ;; esac
	say "kernel $(uname -r), uid $(id -u), mode $mode"
	[ "$(id -u)" -ne 0 ] || die "run it as an ordinary user, not as root"
	systemd-detect-virt --vm --quiet 2>/dev/null ||
		grep -qw hypervisor /proc/cpuinfo || echo "this does not look like a VM"
	for t in unshare ip; do command -v $t >/dev/null 2>&1 || die "$t is missing"; done
	[ -r "$0" ] || die "run it from a file"
	unshare -U -r -n true ||
		die "user or network namespaces are blocked for this user"
	unshare -U -r -n ip link add veth0 type veth peer name veth1 ||
		die "no network administration in the own namespace"
	unshare -U -r -n sh -c 'ip link add veth0 type veth peer name veth1 &&
		echo 1 > /proc/sys/net/ipv6/conf/veth1/keep_addr_on_down' ||
		die "/proc/sys/net is not writable (usual in a container) or IPv6 is missing"
	say "prerequisites: ok"
	[ "$mode" != "--check" ] || exit 0
	if [ "$mode" = "--crash" ]; then
		say "the whole VM should stop in about 10 seconds; Ctrl-C to abort"
		sync
		sleep 5
	fi
	exec unshare -U -r -n sh "$0" --inside "$mode"
fi

# From here on: inside our own user and network namespace.
mode=$2
conf=/proc/sys/net/ipv6/conf/veth1
# first global (scope 00) temporary (flag 0x01) address on veth1
tmpaddr() {
	while read -r a _ _ sc fl dev; do
		[ "$dev" = veth1 ] && [ "$sc" = 00 ] || continue
		[ $((0x$fl & 1)) -eq 1 ] || continue
		echo "$a" | sed 's/..../&:/g; s/:$//'
		return 0
	done < /proc/net/if_inet6
	return 1
}

ip link add veth0 type veth peer name veth1 || die "veth"
echo 0 > $conf/disable_ipv6 || die "IPv6 is off"
echo 2 > $conf/use_tempaddr || die "use_tempaddr"
echo 1 > $conf/keep_addr_on_down || die "keep_addr_on_down"
ip link set veth0 up
ip link set veth1 up
ip addr add 2001:db8:1::1/64 dev veth1 mngtmpaddr || die "mngtmpaddr"

n=0
until t=$(tmpaddr); do
	n=$((n + 1)); [ $n -le 15 ] || die "no temporary address appeared"
	sleep 1
done
sleep 3		# let duplicate address detection finish
say "temporary address: $t"
if [ "$mode" = "--crash" ]; then
	ip addr replace "$t/64" dev veth1 || die "replace"
fi
ip link set veth1 down
sleep 1
if [ "$mode" = "--crash" ]; then
	tmpaddr >/dev/null || { say "NOT REPRODUCED: address not kept over link down"; exit 1; }
	say "deleting the address now"
	ip addr del "$t/64" dev veth1
	say "still running after the delete"
fi
ip link del veth0 &
p=$!
sleep 4
if kill -0 $p 2>/dev/null; then
	say "KERNEL WARNED, NO PANIC: the interface cannot be freed (see dmesg as root)"
	exit 3
fi
[ "$mode" = "--crash" ] && { say "NOT REPRODUCED"; exit 1; }
say "control: ok, nothing happened"
