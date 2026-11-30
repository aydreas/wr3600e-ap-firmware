#!/usr/bin/env python3
"""Port VLAN: the per-port VLAN editor and the wired-network generator.

/etc/config/lanports holds the wired-port roles. /usr/sbin/ap-netgen writes
the whole wired network config from it, /etc/config/lansettings (LAN
feature) and each SSID's numeric VLAN: the bridges, the address interfaces
and the SSIDs' networks, at boot (S17, before netifd), from the Wi-Fi apply
and on a Port VLAN or LAN page save, after which /usr/sbin/ap-net-apply
applies it to the running network. The network panel gets a Port VLAN tile.
"""

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

DANGER = (b"network restart", b"/etc/init.d/network", b"/sbin/wifi",
          b"jffs2reset", b"-c pvid", b"-c pbvlan", b"-c 802.1q")

TILES_REL = "usr/lib/lua/luci/gui_tiles.lua"
TILES_ANCHOR = "return {\n"
TILE = ('\t{ section = "network", id = "portvlan", title = "Port VLAN",\n'
        '\t\turl = "admin/network/lanports", icon = "icon-ethernet" },\n')


def main():
    t = Tree(__file__)
    t.require("usr/lib/lua/luci/controller", "lib/functions/ap-net.sh",
              "etc/config/lansettings")

    netgen = t.script("ap-netgen", forbid=DANGER + (b"network reload", b"ubus"))
    net_apply = t.script("ap-net-apply", forbid=DANGER + (
        b"/etc/ap-net-apply", b"unconfirmed", b"--boot", b"--snapshot"))
    controller = t.source("controller.lua")
    model = t.source("model.lua")
    t.check_ui_text("model.lua")

    t.install("usr/sbin/ap-netgen", netgen, 0o755)
    t.service("ap-netgen")
    t.install("usr/sbin/ap-net-apply", net_apply, 0o755)
    t.install("usr/lib/lua/luci/controller/lanports.lua", controller, 0o644)
    t.install("usr/lib/lua/luci/model/cbi/network/lanports.lua", model, 0o644)
    t.install("etc/config/lanports", t.source("lanports.config"), 0o644)

    t.replace(TILES_REL, TILES_ANCHOR, TILES_ANCHOR + TILE)

    t.commit()


if __name__ == "__main__":
    main()
