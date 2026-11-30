#!/usr/bin/env python3
"""Local device list: Wi-Fi stations and wired LAN clients, without the cloud.

local_devlist.lua builds the list from the wireless ubus service, the bridge
forwarding tables (the uplink port excluded), the ARP table, the address
learner and the local device-name entries; /usr/sbin/local-devlist prints it
for verification. The learner (/usr/sbin/ap-devlearn, a procd service) reads
ARP, DHCP replies and the clients' DHCP requests from one tcpdump per
bridge port, without promiscuous mode, and keeps MAC, address, bridge,
last-seen time and the client's DHCP host name in /tmp/ap-devlearn.table.
Its tcpdump is a copy named ap-devlearn-dump: the
vendor Packet Capture page takes any running tcpdump for its own capture
and stops it with killall. It feeds:
- the vendor Devices page (admin/network/devices): plaintext list and
  details models that keep only the device name as an editable field; a
  Wi-Fi row names its SSID next to the band;
- the dashboard Devices tile, which also serves the page's Status tab;
- the Diagnosis "Devices" step, which only warns about low-rate stations;
- an mcore shim: the vendor mcore.devlist() fails on this image (it indexes
  a nil value) and the Wake on LAN and Administration pages call it. The
  vendor module stays as mcore_vendor.lua; only devlist() is replaced.
"""

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

CBI = "usr/lib/lua/luci/model/cbi/"

# The learner only reads captures: nothing that filters, forwards or
# restarts, and no capture on all interfaces (the kernel then logs every
# frame the archer device sends).
LEARN_FORBIDDEN = (
    b"iptables", b"ebtables", b"nft ", b"bridge-nf", b"brctl", b"ip link",
    b"ifconfig", b"/sbin/wifi", b"network restart", b"wl -i",
    b"-i any", b'"any"',
)

# Vendor features without a backend on this image, or with a cloud backend.
PAGE_FORBIDDEN = (
    b"cmagent", b"uurate", b"ddrate", b"nft-qos", b"macfilter", b"dnsfilter",
    b"admin/network/devices/internet", b"admin/network/devices/vpn",
    b"admin/network/devices/restriction", b"Rate Limit", b"Real-time Rate",
)


def main():
    t = Tree(__file__)
    t.require("usr/lib/lua/luci/controller/diag.lua",
              "usr/lib/lua/luci/view/diag/diag.htm", "usr/sbin/tcpdump",
              "usr/bin/lua", "lib/functions/ap-net.sh")
    t.vendor("usr/lib/lua/luci/description.lua",
             require=(b"admin/diag/device",))
    t.bytecode(CBI + "diag/device.lua")
    t.bytecode(CBI + "devices/devices.lua", require=(
        b"StatusPage", b"admin/network/devices/status",
        b"admin/network/devices/devlist", b"detail=1"))
    t.bytecode(CBI + "devices/devlist.lua", require=(
        b"get_devlist", b"admin/network/devices/devinfo", b"Real-time Rate"))
    t.bytecode(CBI + "devices/devinfo.lua", require=(
        b"Device Information", b"devname", b"uurate"))
    t.bytecode(CBI + "devices/status.lua")
    mcore = t.bytecode("usr/lib/lua/mcore.lua", require=(b"mcore", b"devlist"))
    if t.path("usr/lib/lua/mcore_vendor.lua").exists():
        t.fail("usr/lib/lua/mcore_vendor.lua: already present")

    t.install("usr/lib/lua/local_devlist.lua", t.source("local_devlist.lua"),
              0o644)
    t.install("usr/sbin/ap-devlearn", t.source(
        "ap-devlearn", start=b"#!/usr/bin/lua\n", forbid=LEARN_FORBIDDEN),
        0o755)
    t.service("ap-devlearn", forbid=LEARN_FORBIDDEN)
    t.install("usr/sbin/ap-devlearn-dump", t.vendor("usr/sbin/tcpdump"), 0o755)
    t.install("usr/sbin/local-devlist", t.source(
        "local-devlist", start=b"#!/usr/bin/lua\n"), 0o755)
    t.install(CBI + "diag/device.lua", t.source("diag-device.lua"), 0o644)
    t.install("usr/lib/lua/mcore_vendor.lua", mcore, 0o644)
    t.install("usr/lib/lua/mcore.lua", t.source("mcore.lua"), 0o644)

    t.install(CBI + "devices/devlist.lua", t.source(
        "devlist.lua", start=b"-- Device list of the Devices page",
        forbid=PAGE_FORBIDDEN), 0o644)
    t.install(CBI + "devices/devinfo.lua", t.source(
        "devinfo.lua", start=b"-- Device details of the Devices page",
        forbid=PAGE_FORBIDDEN), 0o644)
    t.install(CBI + "devices/status.lua", t.source(
        "devices-panel.lua",
        forbid=(b"admin/network/mesh", b"admin/diag/device", b"cmagent")),
        0o644)

    t.commit()


if __name__ == "__main__":
    main()
