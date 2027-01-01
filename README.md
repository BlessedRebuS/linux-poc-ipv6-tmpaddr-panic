# Linux IPv6 temporary address kernel panic: PoC

PoC for a double `list_del()` in `net/ipv6/addrconf.c`: an unprivileged local user can panic the whole machine, if the system lets them create user and network namespaces.
**Impact:** local denial of service. No data leak or privilege escalation was demonstrated.

[![The PoC running on Debian 13 as an ordinary user and panicking the kernel](ipv6-tmpaddr-panic.gif)](ipv6-tmpaddr-panic.mp4)

- **Affected:** since v4.6 (commit [`f1705ec197e7`](https://git.kernel.org/linus/f1705ec197e7)) · **Fixed:** in mainline, commit [`ea17fa2a0064`](https://git.kernel.org/linus/ea17fa2a0064) · **CVE:** pending
- **Fix:** [ipv6: Do not mark temporary addresses as permanent](https://lore.kernel.org/r/20261229091217.664217-1-idosch@nvidia.com) by Ido Schimmel
- **Co-reported by:** BlessedRebuS on 2026-12-28, [first public report](https://lore.kernel.org/netdev/20261201122605.8080-1-alex000young@gmail.com/), 2026-12-01

## Test in the Local Lab

Boots a Debian 13 kernel (6.12.117) in QEMU, with no disk and no network, and runs the PoC inside it as uid 1000. The host is not touched.

Needs a Debian or Ubuntu host with `qemu-system-x86_64`, `gcc`, `python3`, `curl`, `xz`. The first run downloads about 110 MB.

```bash
./lab/run-vm.sh              # expect [+] PANIC
./lab/run-vm.sh --control    # same steps without the trigger: expect [-] no panic
KERNEL_DEB=./linux-image-<version>.deb ./lab/run-vm.sh    # another Debian kernel
```

## Test on Your Own VM

Only on a VM you can afford to lose: `--crash` stops the whole machine. The script prints a warning if it does not detect a VM, but it does not stop.

```bash
sh repro.sh              # check the prerequisites only (harmless)
sh repro.sh --control    # same steps without the trigger (harmless)
sh repro.sh --crash      # expect a kernel panic after about 10 seconds
```

Run it as an ordinary user. It needs unprivileged user namespaces, `iproute2` and `util-linux`.

| Exit code | Meaning |
|---|---|
| none | The kernel panicked: vulnerable |
| 0 | Check or control passed |
| 1 | Not reproduced |
| 2 | Cannot run: a prerequisite is missing |
| 3 | The kernel warned but did not panic, and the interface is stuck |

## How it Works

1. Create a veth pair in a new user and network namespace, with `use_tempaddr=2` and `keep_addr_on_down=1`.
2. Add a `mngtmpaddr` address, so the kernel generates a temporary one.
3. `ip addr replace` the temporary address without a lifetime. It is now temporary and permanent.
4. Set the link down. The address leaves the temporary list but is kept, because it is permanent.
5. Delete the address. `ipv6_del_addr()` removes it from the same list again and hits `LIST_POISON1`.

No race is involved.

## Tested Kernels

| Kernel | Result |
|---|---|
| Mainline `a79543c10b20` with KASAN | panic, 3 of 3 |
| Same kernel with the fix | no panic, 0 of 6 |
| Debian 13, full system | panic, 1 of 1 |
| Debian 12 and 13, Ubuntu 22.04, Fedora 45, CentOS Stream 10, AlmaLinux 9 and 10, Amazon Linux 2023, openSUSE Leap 16.1 and Tumbleweed, Arch | panic, 2 of 2 each |
| Alpine 3.25 | warning only |

Apart from the Debian 13 full system, the distribution kernels were booted in a minimal environment.

In Docker, Podman and k3s containers the PoC is blocked with the default settings. It works from a privileged container.

## Files

| File | Purpose |
|---|---|
| [`repro.sh`](repro.sh) | The PoC. |
| [`lab/run-vm.sh`](lab/run-vm.sh) | Local lab: boots a vulnerable kernel in QEMU and runs the PoC. |

## Disclaimer
This repository contains offensive security tooling built <u>for educational purpose only</u>
