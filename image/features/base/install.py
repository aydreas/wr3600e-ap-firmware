#!/usr/bin/env python3
"""Base AP system: the root overlay, R82 board and the single bridge.

The preinit mount_root hook runs ap-overlay.sh: a boot escape window, the
per-build preparation of rootfs_data, then the vendor mount_root (fstools),
with a RAM overlay whenever that fails. recovery_overlay stays disabled.
The WR R82 board DB gives board.d and 99_oem the three-LAN-plus-WAN port
layout. rc.local does the switch marking and keeps the bridge hook off.

The build passes the WR rootfs in AP_WR_ROOTFS.
"""

import os
import pathlib
import re
import shutil
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

BOARD_REL = "etc/board-db/boards/R82"

# recovery_overlay deletes and recreates rootfs_data (taking every free
# eraseblock) whenever /overlay/.fs_state is not ready, which is the case on
# every RAM overlay boot, the boot escape included. The rest are cloud,
# portal, VPN, QoS, DHCP and watchdog daemons this AP does not run.
DISABLED = (
    "recovery_overlay firewall dnsmasq automesh l2portal vlan "
    "cmagent cmsd cwmp hcsh activate udpechoserver wlancheck chilli "
    "https-dns-proxy ipsec openvpn zerotier miniupnpd ddns l2tpd "
    "pptpd xl2tpd nft-qos mosquitto arpbind telnet pingcheck "
    "poe_passthrough odhcpd umdns bcm_alg stubby"
).split()

IGMP_FILES = ("etc/init.d/igmpproxy", "lib/mcast/broadcom.sh",
              "etc/hotplug.d/iface/70-mcast",
              "etc/uci-defaults/61-mcast_config_generate", "bin/mcpd",
              "bin/bcmmcastctl")

# The preinit overlay code only ever mounts rootfs_data and writes inside
# it; volume management, other volumes and the boot state stay out of it.
OVERLAY_REQUIRE = (b"ubi0:rootfs_data", b"mount_root\n", b"ramoverlay",
                   b"AP_OV_KEEP=", b"gpio-39", b"oem:red:internet",
                   b"umount \"$AP_OV_DEBUGFS\"", b".ap_build")
OVERLAY_FORBID = (b"ubimkvol", b"ubirmvol", b"ubiupdatevol", b"ubiformat",
                  b"jffs2reset", b"bcm_bootstate", b"/data", b"reboot",
                  b"firstboot", b"nvram")

NVRAM_COPY = "\tcp -f /etc/wlan/user_nvram.setting /data/.user_nvram.setting\n"

# The cron init adds the vendor's nightly autoupgrade job, which the stub
# refuses, to the crontab at every start.
CRON_AUTOUPGRADE = """\t[ -x /sbin/autoupgrade ] && {
\t\tlocal upgrade_time
\t\tupgrade_time="$(uci_get "system.@system[0].upgrade_time")"
\t\t[ -n "$upgrade_time" ] || upgrade_time=3
\t\tsed -i '/autoupgrade/d' /etc/crontabs/root >/dev/null 2>&1
\t\techo "0 $upgrade_time * * * [ -f /tmp/.timeclock ] && autoupgrade" >> /etc/crontabs/root
\t}

"""

# The single bridge has fixed port roles: the R82 wan-detect hotplug would
# move the LAN ports to br-wan, and 30-apmode would run 'ubus call wireless
# cleanup' on the lan_dhcp ifup and drop the BSS state. rc.local does the
# switch marking.
REMOVED = (
    "etc/hotplug.d/iface/08-wan-detect",
    "etc/hotplug.d/gmac/08-wan-detect",
    "etc/hotplug.d/iface/30-apmode",
)


def main():
    t = Tree(__file__)
    wr_rootfs = pathlib.Path(os.environ.get("AP_WR_ROOTFS", ""))
    board = wr_rootfs / BOARD_REL
    if not (board / "3lans1wan").is_file():
        t.fail("WR R82 board DB not found under %s" % wr_rootfs)

    t.require("etc/rc.d", "lib/preinit", "sbin/mount_root", "sbin/jffs2reset",
              "etc/uci-defaults/99_oem", "etc/dropbear")

    # The AP's 99_oem copies its R92 user NVRAM over /data/.user_nvram.setting.
    # That port list puts the external switch's LAN group on eth3 and breaks
    # the Wi-Fi-to-LAN DHCP path; the WR's R82 NVRAM stays.
    t.replace("etc/uci-defaults/99_oem", NVRAM_COPY, "\t:\n", count=2)
    t.replace("etc/init.d/cron", CRON_AUTOUPGRADE, "")
    # Timed Reboot: the S99 autoreboot init writes the crontab line from
    # system.reboot at every boot.
    t.vendor("etc/init.d/autoreboot", require=(
        b"config_get_bool enable reboot enable 0", b"sed -i '/reboot/d'"))

    t.install("lib/preinit/80_mount_root", t.source("80_mount_root", require=(
        b". /lib/functions/ap-overlay.sh", b"ap_overlay_root",
        b"reboot -f"), forbid=(b"\tramoverlay\n",)), 0o644)
    t.install("lib/functions/ap-overlay.sh", t.source(
        "ap-overlay.sh", require=OVERLAY_REQUIRE, forbid=OVERLAY_FORBID), 0o644)
    t.vendor("lib/functions/preinit.sh", require=(b"ramoverlay()", b"fopivot()"))
    if not t.vendor("sbin/mount_root").startswith(b"\x7fELF"):
        t.fail("sbin/mount_root: not the vendor fstools binary")
    t.install("etc/rc.local", t.source("rc.local", require=(
        b"bridge-nf-call-custom",), forbid=(b"dropbear",)), 0o755)
    for rel in REMOVED:
        t.remove(rel)

    # IGMP snooping is the vendor igmpproxy service (Broadcom mcpd); none of
    # it may set the bridge netfilter hook.
    for rel in IGMP_FILES:
        if b"bridge-nf" in t.vendor(rel):
            t.fail("%s: touches the bridge netfilter hook" % rel)

    services = set(DISABLED)
    for link in sorted(t.path("etc/rc.d").glob("S*")):
        match = re.match(r"S[0-9][0-9](.*)$", link.name)
        if link.is_symlink() and match and match.group(1) in services:
            t.remove("etc/rc.d/" + link.name)

    t.commit()

    # The R82 board DB: three LAN ports plus WAN. The WR board DB spells the
    # label key 'ethernetPortLable'; the AP LuCI IPTV model reads
    # 'ethernetPortLabel'.
    dst = t.path(BOARD_REL)
    shutil.copytree(str(board), str(dst), symlinks=True, dirs_exist_ok=True)
    label = dst / "3lans1wan"
    text = label.read_text()
    if text.count("ethernetPortLable") != 1:
        t.fail("%s/3lans1wan: label key not found exactly once" % BOARD_REL)
    label.write_text(text.replace("ethernetPortLable", "ethernetPortLabel"))

    t.path("etc/dropbear").mkdir(parents=True, exist_ok=True)
    t.path("etc/dropbear").chmod(0o700)


if __name__ == "__main__":
    main()
