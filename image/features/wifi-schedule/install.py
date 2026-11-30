#!/usr/bin/env python3
"""Wi-Fi Schedule: the vendor page and backend.

The vendor wifi_schedule.sh switches all Wi-Fi with /sbin/wifi down and
/sbin/wifi from cron jobs it writes itself; the page writes them on save
("wifi_schedule.sh cron"). The crontab is rebuilt at boot, so an ntp
hotplug after 99-setclock writes them again once the clock is set, which
the vendor script waits for. unload_modules (rmmod of the driver) stays 0.
"""

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

BACKEND = "usr/bin/wifi_schedule.sh"


def main():
    t = Tree(__file__)
    t.require("usr/lib/lua/luci/controller/wifischedule/wifi_schedule.lua",
              "etc/hotplug.d/ntp/99-setclock")
    t.bytecode("usr/lib/lua/luci/model/cbi/wifischedule/wifi_schedule.lua",
               require=(b"/usr/bin/wifi_schedule.sh cron", b"forcewifidown"))
    # The switch, the cron writer, the clock gate and the module unload
    # that only unload_modules=1 enables.
    t.vendor(BACKEND, require=(
        b"/sbin/wifi down", b"\n        /sbin/wifi\n", b"crontab -",
        b"[ -f /tmp/.timeclock ] || _exit 1",
        b'if [[ "${unload_modules}" == "1" ]]; then\n        _unload_modules',
        b"cron) check_cron_status ;;"))
    if t.path("etc/crontabs/root").exists():
        t.fail("etc/crontabs/root: the vendor rootfs ships a crontab")
    t.install("etc/hotplug.d/ntp/99-wifi-schedule", t.script("ntp-hotplug"),
              0o644)
    t.source("uci-defaults")
    t.commit()


if __name__ == "__main__":
    main()
