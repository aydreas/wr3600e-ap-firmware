#!/usr/bin/env python3
"""Wi-Fi: factory key, the apply, WPS removal and the UI.

- The vendor 30_wlan names the SSIDs Cudy-<last four MAC digits> and keys
  them with the factory PIN from bdinfo; the AP's first-boot 99_oem then
  opens the main and MLO SSIDs. The WR keeps the factory key, so that
  override is dropped.
- Every VAP follows its UCI network on the pure Linux bridges; the vendor
  vlan service stays off, so /sbin/wifi must not restart it, and the bridge
  hook (bridge-nf-call-custom) stays off.
- Each VAP's network comes from its numeric vlan option through the
  wired-network generator /usr/sbin/ap-netgen (Port VLAN feature).
- ucitrack runs ap-wifi-apply for the wireless config (set by the
  uci-defaults; ucitrack is a kept setting): it refuses a config hostapd
  would reject or the generator refuses, gives every VLAN SSID its bridge
  and then execs the vendor /sbin/wifi.
- WPS: wlan00.wps_disabled=1 becomes nvram wps_disabled=1 in the vendor
  bcm_uci2nv.sh, which the vendor hostapd config generator turns into
  wps_state=0 on every BSS. Both button paths only record the event and the
  WSC LED callback is a no-op. The page is blocked and its tile hidden by
  the LuCI feature.
- The vendor driver brings a radio's first BSS back on the air when the
  first WPA3 client joins another SSID of that radio, even with that BSS
  disabled; a vendor join hook (/etc/wireless/assoc/10-bss-down) takes
  every disabled SSID down again, as the vendor stop does.
- The SSID dialog is a plaintext model around the vendor one (kept as
  multi_ssid_add_edit_ssid_vendor.lua) that drops the controls without a
  backend: enterprise/OWE and RADIUS, SSID isolation, the rate limits. The
  uci-defaults hide the MLO tab with the vendor's own mld0.ui_hidden flag.
- The band page is a plaintext model around the vendor one (kept as
  multi_ssid_config_vendor.lua): while the band's SSID is not up the vendor
  channel (and 5 GHz width) list holds only Auto, and every submit of the
  page would store it; such a list also gets the radio's saved value.
"""

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

NET_CONFIG_OLD = '''	config_get mode "$vif" mode
	if [ x"$(uci -q get system.board.type)" == x"router" -o x"$mode" == x"sta" ]; then
		config_get cfg "$vif" network
	else
		cfg="lan"
	fi
'''
NET_CONFIG_NEW = '''	config_get cfg "$vif" network
	[ -z "$cfg" ] && cfg="lan"
'''

OPEN_WIFI = """\
	set wireless.wlan00.encryption='none'
	set wireless.wlan00.key=''
	set wireless.wlan10.encryption='none'
	set wireless.wlan10.key=''
	set wireless.mld0.encryption='none'
	set wireless.mld0.key=""
"""

WPS_DANGER = (b"hotplug-call", b"wps_pbc", b"hostapd_cli", b"config_load",
              b"wscon", b"smton", b"/sbin/wifi")

APPLY_DANGER = (b"network restart", b"/etc/init.d/network", b"rmmod",
                b"ubus call wireless cleanup", b"wl -i", b"hostapd_cli")

# The vendor chain that keeps WPS off: the UCI flag of the main SSID becomes
# the global nvram flag, which the hostapd config generator reads.
WPS_UCI2NV = (b"config_get wps_disabled wlan00 wps_disabled",
              b"nvram set wps_disabled=1")
WPS_HAPD = (b"wps_disabled", b"wps_state")

BSS_DOWN = "etc/wireless/assoc/10-bss-down"
# The join hook only takes disabled BSSes down: no restart, no bring-up.
BSS_DOWN_DANGER = (b"/sbin/wifi\n", b"bss up", b"hostapd_cli", b"network restart",
                   b"nvram set", b"uci set", b"uci commit")

SSID_MODEL = "usr/lib/lua/luci/model/cbi/wireless/multi_ssid_add_edit_ssid.lua"
SSID_VENDOR = SSID_MODEL[:-4] + "_vendor.lua"
# The vendor dialog's options the wrapper drops or filters.
SSID_OPTIONS = (b"nas_id", b"radius_server", b"radius_port", b"radius_secret",
                b"ssid_isolation", b"bandwidth_control", b"ddrate", b"uurate",
                b"bandwidth_control_sta", b"sta_ddrate", b"sta_uurate",
                b"encryption", b"wpa2wpa3", b"vlan")

BAND_MODEL = "usr/lib/lua/luci/model/cbi/wireless/multi_ssid_config.lua"
BAND_VENDOR = BAND_MODEL[:-4] + "_vendor.lua"
# The live channel list, the Auto-only lists and their option names.
BAND_TOKENS = (b"getiwinfo", b"freqlist", b"htbw", b"channel", b"auto",
               b"Advanced Settings")


def main():
    t = Tree(__file__)

    t.replace("etc/uci-defaults/99_oem", OPEN_WIFI, "")
    t.replace("sbin/wifi", NET_CONFIG_OLD, NET_CONFIG_NEW)
    t.replace("sbin/wifi", "\t/etc/init.d/vlan restart\n", "\t:\n")
    t.replace("sbin/bcm_bridge_setup", NET_CONFIG_OLD, NET_CONFIG_NEW)
    t.replace("etc/sysctl.conf", "net.bridge.bridge-nf-call-custom=1\n",
              "net.bridge.bridge-nf-call-custom=0\n")

    t.install("usr/sbin/ap-wifi-apply", t.script(
        "ap-wifi-apply", forbid=APPLY_DANGER), 0o755)
    t.replace("etc/config/ucitrack",
              "config wireless\n\toption exec /sbin/wifi\n",
              "config wireless\n\toption exec /usr/sbin/ap-wifi-apply\n")
    t.source("uci-defaults", require=(b"wireless.wlan00.wps_disabled='1'",))

    # The vendor event script runs every script in /etc/wireless/<event>/.
    t.vendor("etc/wireless/hotplug.sh",
             require=(b'for script in $(ls /etc/wireless/$1/*',))
    if t.path(BSS_DOWN).exists():
        t.fail("%s: already present" % BSS_DOWN)
    t.install(BSS_DOWN, t.script("bss-down", require=(b"bss down",),
                                 forbid=BSS_DOWN_DANGER), 0o755)

    t.require("etc/rc.button/wps", "etc/hotplug.d/button/50-wps",
              "etc/wireless/wsc/10-led.sh")
    t.install("etc/hotplug.d/button/50-wps",
              t.script("wps-hotplug", forbid=WPS_DANGER), 0o755)
    t.install("etc/rc.button/wps",
              t.script("wps-button", forbid=WPS_DANGER), 0o755)
    t.install("etc/wireless/wsc/10-led.sh",
              t.script("wps-led.sh", forbid=(b"oem:green:wps",)), 0o755)
    t.vendor("lib/wifi/bcm_uci2nv.sh", require=WPS_UCI2NV)
    t.vendor("lib/libnv2hapdcfg.so", require=WPS_HAPD)

    vendor = t.bytecode(SSID_MODEL, require=SSID_OPTIONS)
    if t.path(SSID_VENDOR).exists():
        t.fail("%s: already present" % SSID_VENDOR)
    t.install(SSID_VENDOR, vendor, 0o644)
    t.install(SSID_MODEL, t.source("ssid-dialog.lua"), 0o644)
    vendor = t.bytecode(BAND_MODEL, require=BAND_TOKENS)
    if t.path(BAND_VENDOR).exists():
        t.fail("%s: already present" % BAND_VENDOR)
    t.install(BAND_VENDOR, vendor, 0o644)
    t.install(BAND_MODEL, t.source("band-page.lua"), 0o644)
    # The MLO tab is shown unless mld0.ui_hidden is 1.
    t.bytecode("usr/lib/lua/luci/model/cbi/wireless/config.lua",
               require=(b"ui_hidden", b"multi_ssid_mlo"))

    t.commit()


if __name__ == "__main__":
    main()
