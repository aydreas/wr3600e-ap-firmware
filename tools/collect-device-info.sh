#!/bin/sh
# Runs ON the router (BusyBox ash) and writes a tar of read-only diagnostics to stdout.
# Changes nothing on the device.
# Usage from the host:
#   ssh root@<ap-ip> 'sh -s' < tools/collect-device-info.sh > device-info.tar

d=/tmp/devinfo
rm -rf $d && mkdir -p $d

run() { # run <outfile> <command...>
  f=$1; shift
  { echo "# $*"; "$@" 2>&1; } > "$d/$f"
}

run version.txt         cat /proc/version /etc/openwrt_release /etc/openwrt_version
run cmdline.txt         cat /proc/cmdline
run cpuinfo.txt         cat /proc/cpuinfo
run meminfo.txt         cat /proc/meminfo
run iomem.txt           cat /proc/iomem
run mtd.txt             cat /proc/mtd
run partitions.txt      cat /proc/partitions
run mounts.txt          cat /proc/mounts
run dmesg.txt           dmesg
run lsmod.txt           lsmod
run ps.txt              ps w
run ubinfo.txt          ubinfo -a
run ubi_sysfs.txt       sh -c 'for u in /sys/class/ubi/ubi0; do [ -d "$u" ] || continue; for f in eraseblock_size min_io_size avail_eraseblocks total_eraseblocks bad_peb_count reserved_for_bad; do echo "$f=$(cat "$u/$f" 2>/dev/null)"; done; done; for v in /sys/class/ubi/ubi0/ubi0_* /sys/class/ubi/ubi0_*; do [ -d "$v" ] || continue; echo "== $v"; for f in name volume_id type data_bytes usable_eb_size reserved_ebs; do echo "$f=$(cat "$v/$f" 2>/dev/null)"; done; done'
run rootfsdev.txt       sh -c '/etc/get_rootfs_dev.sh; bcm_bootstate'
run fw_printenv.txt     fw_printenv
run sysinfo.txt         sh -c 'for f in /tmp/sysinfo/*; do echo "== $f"; cat "$f"; done'
run bdinfo.txt          sh -c 'for k in mac board model country factory sn hw_ver; do echo "$k=$(bdinfo $k)"; done'
run nvram.txt           nvram show
run nvram_kernel.txt    nvram kshow
run ip_link.txt         ip -d link show
run ip_addr.txt         ip addr show
run bridge.txt          sh -c 'brctl show; bridge link show; bridge vlan show'
run ethswctl_unit0.txt  sh -c 'ethswctl -c pmap; ethswctl -c swinfo -n 0'
run ethswctl_unit1.txt  sh -c 'ethswctl -c swinfo -n 1; for p in 0 1 2 3 8; do ethswctl -c phy-crossbar -n 1 -p $p; done'
run ethswctl_regs.txt   sh -c 'ethswctl -c regaccess -v 0x0230 -l 4 -n 1; ethswctl -c regaccess -v 0x02e8 -l 4 -n 1'
run wl.txt              sh -c 'for i in wl0 wl1; do echo "== $i"; wl -i $i ver; wl -i $i revinfo; wl -i $i cap; wl -i $i bss; done'
run uci.txt             uci export
run gpio.txt            cat /sys/kernel/debug/gpio
run leds.txt            ls /sys/class/leds
run thermal.txt         sh -c 'cat /sys/class/thermal/thermal_zone*/temp'

mkdir -p $d/device-tree
cp -r /proc/device-tree/. $d/device-tree/ 2>/dev/null
[ -f /sys/firmware/fdt ] && cp /sys/firmware/fdt $d/fdt.dtb

tar -C /tmp -cf - devinfo
rm -rf $d
