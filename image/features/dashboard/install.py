#!/usr/bin/env python3
"""Dashboard: the local Status panel and equal-height status panels.

The vendor wizard panel polls the absent cloud agent; its model is replaced
by a plaintext panel with the operation mode, address, gateway and uplink
state. The status-panel row becomes a grid so the panels in a row share one
height.
"""

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

INDEX_REL = "usr/lib/lua/luci/view/themes/bootstrap/index.htm"
STATUS_REL = "usr/lib/lua/luci/model/cbi/system/wizard.lua"

STATUS_CSS = (
    "\t\t/* Equal-height dashboard status panels. */\n"
    "\t\t.status-panel-row {\n"
    "\t\t\tdisplay: grid;\n"
    "\t\t\tgrid-auto-rows: max-content;\n"
    "\t\t\talign-items: stretch;\n"
    "\t\t}\n"
    "\t\t.status-panel-row:before,\n"
    "\t\t.status-panel-row:after {\n"
    "\t\t\tcontent: none;\n"
    "\t\t\tdisplay: none;\n"
    "\t\t}\n"
    "\t\t@media (min-width: 1200px) {\n"
    "\t\t\t.status-panel-row { grid-template-columns: repeat(3, minmax(0, 1fr)); }\n"
    "\t\t}\n"
    "\t\t@media (min-width: 992px) and (max-width: 1199px) {\n"
    "\t\t\t.status-panel-row { grid-template-columns: repeat(2, minmax(0, 1fr)); }\n"
    "\t\t}\n"
    "\t\t.status-panel-row > [class*=\"col-\"] {\n"
    "\t\t\twidth: auto;\n"
    "\t\t\tfloat: none;\n"
    "\t\t\tdisplay: flex;\n"
    "\t\t}\n"
    "\t\t.status-panel-row .status-panel {\n"
    "\t\t\twidth: 100%;\n"
    "\t\t\tdisplay: flex;\n"
    "\t\t}\n"
    "\t\t.status-panel-row .status-panel > .panel {\n"
    "\t\t\twidth: 100%;\n"
    "\t\t\tdisplay: flex;\n"
    "\t\t\tflex-direction: column;\n"
    "\t\t}\n"
    "\t\t.status-panel-row .status-panel .panel-footer {\n"
    "\t\t\tmargin-top: auto;\n"
    "\t\t}\n"
)


def main():
    t = Tree(__file__)
    t.vendor(STATUS_REL)

    status = t.source("status-panel.lua", forbid=(
        b"pingcheck", b"network.interface.wan", b"admin/wizard",
        b"Quick Setup", b"LAN Address", b"1.1.1.1", b"8.8.8.8",
        b'translate("Internet")'))
    t.install(STATUS_REL, status, 0o644)

    t.replace(INDEX_REL, '<div class="row clearfix">',
              '<div class="row clearfix status-panel-row">')
    t.replace(INDEX_REL, "\t</style>", STATUS_CSS + "\t</style>")

    t.commit()


if __name__ == "__main__":
    main()
