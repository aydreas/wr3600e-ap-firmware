#!/usr/bin/env python3
"""System: R82 LEDs, the reset button and the time-sync hook.

- ap-leds, a procd daemon behind the vendor led service name, drives the
  R82 LEDs live: the ports by the kernel netdev trigger, the Wi-Fi bands from
  hostapd and the vendor restart, internet from the gateway, status from
  the wired-network apply. The vendor led service and rc.led
  (R92 LEDs, pingcheck) are replaced.
- The reset button is the vendor handler (/etc/reset: 2 s, preset
  restore, which falls back to firstboot; 60 s, jffs2reset), installed as
  /etc/rc.button/reset at build time with a short prologue: presses before
  the boot finished do not count, the hold blinks every LED through
  ap-leds, and on a boot without the flash overlay a hold runs ap-reset,
  which empties rootfs_data and removes the NVRAM working copies in /data
  as firstboot does. A short press stays a no-op: the vendor starts WPS
  only without /etc/rc.button/wps, the WPS feature's logging no-op. 99_oem
  would move the unpatched handler over it on the first boot.
- sysntpd stays the vendor script. The ntp hotplug that marks the clock as
  set (/tmp/.timeclock, needed by the Wi-Fi Schedule) reloads the firewall
  only when that service is enabled.
"""

import os
import pathlib
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

# The handler runs the vendor reset commands and ap-reset, nothing else.
BUTTON_FORBID = ("bcm_bootstate", "network restart", "/sbin/wifi", "smton",
                 "cleanup", "wps_pbc", "hostapd_cli", "wpa_cli",
                 "ubiupdatevol", "ubirmvol", "ubimkvol", "ubiformat",
                 "/data", "rm -r", "mtd ", "set_state")
# The vendor's short press starts WPS only without this handler.
WPS_GATE = '\t\t[ -f "/etc/rc.button/wps" ] || {\n'

RESET_ANCHOR = "OVERLAY=\"$( grep ' /overlay ' /proc/mounts )\"\n"
RESET_PROLOGUE = """
# The image: presses before the boot finished do not count; ap-leds blinks
# every LED while ap-reset.armed holds the press uptime. Without the flash
# overlay (a boot on the RAM overlay) the vendor reset cannot clear
# rootfs_data, so a hold of 2 s or longer runs ap-reset instead.
PRESSED=/var/run/ap-reset.pressed
ARMED=/var/run/ap-reset.armed
case "$ACTION" in
pressed)
	[ -f /var/run/init.done ] || return 0
	read -r up _ </proc/uptime
	echo "${up%%.*}" >"$PRESSED"
;;
timeout)
	[ -f "$PRESSED" ] && cp "$PRESSED" "$ARMED"
;;
released)
	[ -f "$PRESSED" ] || return 0
	rm -f "$PRESSED"
	[ "${SEEN:-0}" -ge 2 ] 2>/dev/null || rm -f "$ARMED"
;;
esac
if ! grep -q ' /overlay ubifs ' /proc/mounts; then
	[ "$ACTION" = pressed ] && return 2
	if [ "$ACTION" = released ] && [ "${SEEN:-0}" -ge 2 ] 2>/dev/null; then
		{ /usr/sbin/ap-reset || rm -f "$ARMED"; } >/dev/null 2>&1 &
	fi
	return 0
fi
"""
# SEEN is the time since the last release here, so this never tracked the
# hold; the LED daemon shows it.
RESET_PRESS_LEDS = """\tif [ "$SEEN" -ge 60 ]; then
\t\techo "all led slow" >> /dev/console
\t\tall_led_slow
\telif [ "$SEEN" -ge 2 ]; then
\t\techo "all led quick" >> /dev/console
\t\tall_led_quick
\tfi

"""
RESET_FAILSAFE = "\t. /etc/diag.sh\n\tset_state failsafe\n"


def reset_handler(vendor):
    """The vendor /etc/reset with the image's prologue; a failed reset ends
    the LED blink."""
    text = vendor
    for old, new in (
            (RESET_ANCHOR, RESET_ANCHOR + RESET_PROLOGUE),
            (RESET_PRESS_LEDS, ""),
            (RESET_FAILSAFE, "\t# The LED daemon shows the hold.\n"),
            ("\t\t\tpreset restore && reboot &\n",
             '\t\t\t{ preset restore && reboot || rm -f "$ARMED"; } &\n'),
            ("\t\t\tjffs2reset -y && reboot &\n",
             '\t\t\t{ jffs2reset -y && reboot || rm -f "$ARMED"; } &\n'),
            ("\t\tpreset restore && reboot &\n",
             '\t\t{ preset restore && reboot || rm -f "$ARMED"; } &\n')):
        if text.count(old) != 1:
            raise ValueError("etc/reset: %r not found exactly once" % old)
        text = text.replace(old, new)
    return text
# ap-reset empties rootfs_data and removes the three NVRAM working copies.
RESET_FORBID = (b"bcm_bootstate", b"jffs2reset", b"preset", b"firstboot",
                b"ubirmvol", b"ubimkvol", b"ubiformat", b"rm -r", b"licenses",
                b"mtd ", b"nvram set", b"nvram commit")

# No Wi-Fi or network restart, no driver call, no mesh/MLO slot, no
# bridge hook, and no netdev state as a Wi-Fi signal.
LED_FORBID = (
    b"/sbin/wifi", b"wl -i", b"network restart", b"bridge-nf", b"bss up", b"bss down",
    b"wl0.3", b"wl1.3", b"wl0.4", b"wl1.4", b"operstate", b"carrier",
    b"pingcheck",
)


def main():
    t = Tree(__file__)

    leds = t.script("ap-leds", forbid=LED_FORBID)
    calls = re.findall(rb"hostapd_cli[^\n]*", leds)
    if not calls or any(not c.startswith(b'hostapd_cli -i "$1" status ')
                        for c in calls):
        t.fail("ap-leds: hostapd_cli is used for anything but status")
    # The rounds wait on a FIFO.
    t.require("usr/bin/mkfifo", "lib/functions/ap-net.sh")
    t.install("usr/sbin/ap-leds", leds, 0o755)
    t.vendor("etc/init.d/led", require=(b"load_led", b"sh /etc/rc.led"))
    t.service("led")
    t.vendor("etc/rc.led", require=(b"pingcheck",))
    t.remove("etc/rc.led")

    t.require("etc/rc.button/reset", "etc/rc.button/wps", "usr/sbin/ubiupdatevol",
              "sbin/jffs2reset", "sbin/preset", "sbin/firstboot",
              "lib/functions/leds.sh")
    vendor = t.vendor("etc/reset", require=(
        b'"$SEEN" -ge 60', b'"$SEEN" -ge 2', b"system.board.firstboot",
        b"[ -f /var/run/config.md5 ] || return 0", b"\treturn 2\n",
        WPS_GATE.encode())).decode()
    try:
        handler = reset_handler(vendor)
    except ValueError as e:
        t.fail(str(e))
    for token in BUTTON_FORBID:
        if token in handler:
            t.fail("etc/reset: the patched handler contains %r" % token)
    t.install("etc/rc.button/reset", handler, 0o755)
    t.remove("etc/reset")
    t.install("usr/sbin/ap-reset", t.script("ap-reset", forbid=RESET_FORBID),
              0o755)
    t.replace("etc/uci-defaults/99_oem",
              "mv /etc/reset /etc/rc.button/reset\n", ":\n")

    t.replace("etc/hotplug.d/ntp/99-setclock", "\t\tfw3 -q reload\n",
              "\t\t/etc/init.d/firewall enabled && fw3 -q reload\n", count=2)
    link = t.path("etc/rc.d/S98sysntpd")
    if not link.is_symlink():
        t.link("etc/rc.d/S98sysntpd", "../init.d/sysntpd")
    elif os.readlink(link) != "../init.d/sysntpd":
        t.fail("etc/rc.d/S98sysntpd: links to %s" % os.readlink(link))

    t.commit()


if __name__ == "__main__":
    main()
