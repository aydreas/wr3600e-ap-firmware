#!/usr/bin/env python3
"""LAN settings: the address editor, the management VLAN and the LAN status.

/etc/config/lansettings holds the address mode and the optional management
VLAN; the wired-network generator /usr/sbin/ap-netgen (Port VLAN feature)
writes the network config from it, and a page save runs it with a live
apply. The vendor admin/network/lan models are replaced by plaintext ones
that report the local DHCP/static state instead of wan placeholders, and
the panel's LAN tile opens the new page.

In DHCP mode /usr/sbin/ap-fallback (a procd service plus an iface hotplug)
raises the vendor address 192.168.10.254 on the management bridge while
there is no lease, through netifd's up/down calls on network.fallback.

/lib/functions/ap-net.sh holds the shell helpers the network scripts, the LED
daemon and the address learner's service share.
"""

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

# The legacy LAN config page is blocked; the LAN tile opens the new page.
TILES_REL = "usr/lib/lua/luci/gui_tiles.lua"
TILES_ANCHOR = "return {\n"
TILE = '\t{ section = "network", id = "lan", url = "admin/network/lansettings" },\n'

# The vendor DHCP script flushes br-lan whenever its first address differs
# from the lease or from network.lan.ipaddr. On a live DHCP/static switch the
# old lease and the new address coexist briefly, and the flush removes
# netifd's addresses and default route; netifd alone owns them here.
DHCP_REL = "lib/netifd/dhcp.script"
DHCP_SETUP_FLUSH = (
    '\t[ "router" = "$(uci -q get system.board.type)" ] || {\n'
    "\t\tlocal br_ip=$(ifconfig br-lan | grep inet | awk '{print $2}' | awk -F: '{print $2}')\n"
    '\t\t[ x"$br_ip" != x"$ip" ] && {\n'
    "\t\t\tip -4 addr flush dev br-lan\n"
    "\t\t}\n"
    "\t}\n"
)
DHCP_DECONFIG_FLUSH = (
    '\t[ "router" = "$(uci -q get system.board.type)" ] || {\n'
    "\t\tlocal br_ip=$(ifconfig br-lan | grep inet | awk '{print $2}' | awk -F: '{print $2}')\n"
    "\t\tlocal lan_ip=$(uci -q get network.lan.ipaddr)\n"
    "\t\tlocal lan_mask=$(uci -q get network.lan.netmask)\n"
    '\t\t[ x"$br_ip" != x"$lan_ip" ] && {\n'
    "\t\t\tip -4 addr flush dev br-lan\n"
    "\t\t\tifconfig br-lan $lan_ip netmask $lan_mask\n"
    "\t\t}\n"
    "\t}\n"
)

RESTART = (b"network restart", b"/sbin/wifi", b"wifi restart")
PLACEHOLDERS = (b"0.0.0.0", b"network.interface.wan", b"pingcheck",
                b"admin/network/lan/config")


def main():
    t = Tree(__file__)
    t.require("usr/lib/lua/luci/model/cbi/lan/lan.lua",
              "usr/lib/lua/luci/model/cbi/lan/status.lua",
              "usr/lib/lua/luci/model/cbi/network")

    lib = t.source("ap-net.sh", forbid=RESTART)
    controller = t.source("controller.lua")
    model = t.source("model.lua")
    state = t.source("lanstate.lua")
    page = t.source("lan-page.lua", forbid=PLACEHOLDERS)
    status = t.source("lan-status.lua", forbid=PLACEHOLDERS)
    fallback = t.script("ap-fallback", forbid=RESTART + (
        b"ip addr", b"ifconfig", b"network reload"))
    fallback_hotplug = t.script("ap-fallback.hotplug", forbid=RESTART)
    for name in ("model.lua", "lan-status.lua", "lan-page.lua"):
        t.check_ui_text(name)

    t.install("lib/functions/ap-net.sh", lib, 0o644)
    t.install("usr/lib/lua/luci/controller/lansettings.lua", controller, 0o644)
    t.install("usr/lib/lua/luci/model/cbi/network/lansettings.lua", model, 0o644)
    t.install("usr/lib/lua/luci/lanstate.lua", state, 0o644)
    t.install("usr/lib/lua/luci/model/cbi/lan/lan.lua", page, 0o644)
    t.install("usr/lib/lua/luci/model/cbi/lan/status.lua", status, 0o644)
    t.install("etc/config/lansettings", t.source("lansettings.config"), 0o644)
    t.install("usr/sbin/ap-fallback", fallback, 0o755)
    t.service("ap-fallback", forbid=RESTART)
    t.install("etc/hotplug.d/iface/90-ap-fallback", fallback_hotplug, 0o644)
    t.install("etc/sysctl.d/12-promote-secondaries.conf",
              t.source("promote-secondaries.conf"), 0o644)

    t.replace(TILES_REL, TILES_ANCHOR, TILES_ANCHOR + TILE)

    t.replace(DHCP_REL, DHCP_SETUP_FLUSH + '\tproto_send_update "$INTERFACE"\n',
              '\tproto_send_update "$INTERFACE"\n')
    t.replace(DHCP_REL, DHCP_DECONFIG_FLUSH + "}\n", "}\n")
    if "addr flush" in t.text(DHCP_REL) or "ifconfig br-lan" in t.text(DHCP_REL):
        t.fail("%s: a br-lan flush is left" % DHCP_REL)

    t.commit()


if __name__ == "__main__":
    main()
