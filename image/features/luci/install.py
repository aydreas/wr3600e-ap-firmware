#!/usr/bin/env python3
"""LuCI core safety: error handling, the apply contract, blocked and hidden
pages, and the firmware-command stubs.

- A failed panel or dialog shows an error instead of reloading the whole
  page (the vendor reload loops the UI on one broken panel).
- Save & Apply starts the vendor luci-reload for the saved configs,
  detached, as the vendor servicectl did; luci-reload skips the network,
  DHCP, firewall and QoS configs (the feature generators apply those) and
  reloads the rest through ucitrack: the LED switch (led) and the Wi-Fi
  (ap-wifi-apply, then the vendor /sbin/wifi). The dialog says
  "Configuration saved." without polling and then reloads the page, except
  after an SSID delete or toggle, where the vendor view refreshes only the
  SSID tables; when the Wi-Fi check refuses the config, it says so and
  stays open.
- forbidden.lua blocks the firmware update routes, the vendor JSON-RPC
  tree, service control, the setup wizard and the pages without a backend
  here. A plaintext luci.gui around the vendor module (kept as
  luci.gui_vendor) hides the matching tiles, Setup tabs, dashboard slides
  and Diagnosis steps, offers no wizard, and adds the image's own pages
  from luci.gui_tiles, the list the other features extend. The vendor
  Backup / Restore and Reset pages are shown while the settings are on
  flash.
- The Diagnosis wireless step reads the Wi-Fi config and status; it runs
  no radio scan.
- The Administration page has no Local Managers choice: only the firewall,
  which is off, enforces "Specified Devices".
- sysupgrade refuses to flash and passes only the configuration backup and
  restore to the vendor script; autoupgrade refuses to run. The vendor
  firstboot and preset are the reset.
"""

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

VIEW = "usr/lib/lua/luci/view/"
VENDOR_SYSUPGRADE = "usr/libexec/sysupgrade.vendor"

# The vendor catalogs translate this message; the JS form survives
# translations that contain a quote.
APPLY_MESSAGE = "<%:Configuration saved.%>"
APPLY_MESSAGE_JS = ('<%=require("luci.util").serialize_json('
                    'translate("Configuration saved."))%>')
# The saved configs go to luci-reload (with their ucitrack affects, as the
# vendor servicectl did), detached: a Wi-Fi restart takes about 100 s. The
# Wi-Fi check runs first, so the dialog knows whether it refused the config.
APPLY_LUA = '''\tlocal sys = require "luci.sys"
\tlocal wifi_refused, reload = false, ""
\tif #parsechain > 0 then
\t\tfor i, c in ipairs(uci:apply(parsechain, true)) do
\t\t\tif i > 1 and c:match("^[%w_-]+$") then
\t\t\t\treload = reload .. " " .. c
\t\t\t\tif c == "wireless" then
\t\t\t\t\twifi_refused = sys.call("/usr/sbin/ap-wifi-apply --check >/dev/null 2>&1") ~= 0
\t\t\t\tend
\t\t\tend
\t\tend
\t\tsys.call("/sbin/start-stop-daemon -S -b -x /sbin/luci-reload --" .. reload)
\tend
'''
WIFI_REFUSED_TEXT = ("These Wi-Fi settings could not be used. "
                     "Check the SSID and password and save again.")
WIFI_REFUSED_JS = '''\t\t\t<% if wifi_refused then %>
\t\t\t$('#cbi-apply-div .fa-spinner').hide();
\t\t\te.innerHTML = <%=require("luci.util").serialize_json(translate("''' \
    + WIFI_REFUSED_TEXT + '''"))%>;
\t\t\t$('<p><button type="button" class="btn btn-primary"></button></p>')
\t\t\t\t.insertAfter(e).find('button')
\t\t\t\t.text(<%=require("luci.util").serialize_json(translate("OK"))%>)
\t\t\t\t.one('click', done);
\t\t\t<% else %>
\t\t\tsetTimeout(done, 1000);
\t\t\t<% end %>
'''

GUI = "usr/lib/lua/luci/gui.lua"
GUI_VENDOR = "usr/lib/lua/luci/gui_vendor.lua"
GUI_TILES = "usr/lib/lua/luci/gui_tiles.lua"
ADMIN = "usr/lib/lua/luci/model/cbi/system/administration.lua"
ADMIN_VENDOR = "usr/lib/lua/luci/model/cbi/system/administration_vendor.lua"

DIAG_WIRELESS = "usr/lib/diag/wireless.sh"
DIAG_SCAN = '''iface_scan() {
	local iface="$1"
	local ifname=$(uci -q get wireless.${iface}.ifname)

	[ -n "$ifname" ] || return
	ubus call wireless notify "{\\"iface\\":\\"$iface\\",\\"cmd\\":\\"scan\\",\\"argu\\":\\"\\"}"
}

'''
DIAG_SCAN_STEP = '''diag_wireless() {
	iface_scan wlan00
	iface_scan wlan10
	sleep 5
}

'''
# The scan list of the AP radios; only status and config reads stay.
DIAG_APLIST = ('''\tubus call wireless aplist '{"iface":"%s"}' '''
               '''>> "$WIRELESS_LOG_FILE" 2> /dev/null\n''')


def patch_reload_on_error(t):
    xhr_old = '''\t$(cbid).load(url, data, function(response,status,xhr) {
\t\tif ("success" == status) {
\t\t\tcbi_load_callback(cbid);
\t\t\tif (callback)
\t\t\t\tcallback();
\t\t} else {
\t\t\twindow.location.reload();
\t\t}
\t});
'''
    xhr_new = xhr_old.replace(
        "\t\t\twindow.location.reload();\n",
        "\t\t\t$(cbid).html('<div class=\"alert alert-danger\">"
        "Failed to load this panel.</div>');\n")
    modal_old = '''\t$(content).load(url, data, function (response, status, xhr) {
\t\tif ("success" == status) {
\t\t\tclearTimeout(timerShowLoading);
\t\t\t$(content).css('display', 'block');
\t\t\tcbi_load_callback(modal);
\t\t\tcbi_center_modal(modal);
\t\t} else {
\t\t\twindow.location.reload();
\t\t}
\t});
'''
    modal_new = modal_old.replace(
        "\t\t\twindow.location.reload();\n",
        "\t\t\tclearTimeout(timerShowLoading);\n"
        "\t\t\t$(content).html('<div class=\"alert alert-danger\">"
        "Failed to load this dialog.</div>').css('display', 'block');\n")
    for rel in t.glob("www/luci-static/*/js/cbi.js"):
        t.replace(rel, xhr_old, xhr_new)
        t.replace(rel, modal_old, modal_new)


def patch_apply(t):
    rel = "sbin/luci-reload"
    t.replace(rel, '''apply_config() {
\tconfig_get init "$1" init
''', '''apply_config() {
\t# Reloading these restarts the network or starts daemons; the feature
\t# generators apply them instead. config_foreach passes the section name
\t# in $1 and the config name in $2; the section is anonymous.
\tcase "${2:-$1}" in
\t\tnetwork|dhcp|odhcpd|firewall|qos|upnpd|miniupnpd|ddns)
\t\t\tlogger -t luci "Skipping reload of ${2:-$1}"
\t\t\treturn 0
\t\t\t;;
\tesac

\tconfig_get init "$1" init
''')
    # A save never starts a service that is off at boot: the vendor pages
    # also commit the configs of the disabled services (nft-qos with every
    # SSID save, for one).
    t.replace(rel, '\tconfig_get test "$1" test\n',
              '\tconfig_get test "$1" test\n'
              '\t[ -n "$init" ] && ! /etc/init.d/"$init" enabled 2>/dev/null && {\n'
              '\t\tlogger -t luci "Skipping reload of $2: $init is off at boot"\n'
              '\t\tinit=\n'
              '\t}\n')

    rel = VIEW + "cbi/apply_xhr.htm"
    anchor = '<%\n\tlocal uci = require "luci.model.uci".cursor()\n'
    t.replace(rel, anchor, anchor + APPLY_LUA)
    # The dialog reports the save right away, without the servicectl
    # restart or its status polling.
    t.replace_between(rel, "<% if #parsechain > 0 then %>",
                      "<% else %>\n\tupdateApplyModal()\n<% end %>",
                      "updateApplyModal()")
    t.replace(rel, "'<%:Configuration applied.%>'", APPLY_MESSAGE_JS)
    # A refused Wi-Fi config keeps the dialog open with its message until
    # the user closes it. With wait (an SSID delete or toggle) the page
    # stays as it is, as the vendor's did; that view refreshes the SSID
    # tables itself.
    t.replace(rel, "\t\t\tsetTimeout(function() {\n"
              "\t\t\t\t$(e).closest('.modal').modal('hide');\n",
              "\t\t\tvar done = function() {\n"
              "\t\t\t\t$(e).closest('.modal').modal('hide');\n"
              "\t\t\t\t<% if not wait then %>\n")
    t.replace(rel, "\t\t\t}, 1000);\n\t\t<% end %>\n",
              "\t\t\t\t<% end %>\n\t\t\t};\n" + WIFI_REFUSED_JS + "\t\t<% end %>\n")

    for rel in t.glob(VIEW + "themes/*/footer.htm"):
        t.replace(rel, "<%:Configuration applied.%>", APPLY_MESSAGE)


def install_gui(t):
    vendor = t.bytecode(GUI, require=(b"luci.gui", b"show_section",
                                      b"show_wizard"))
    if t.path(GUI_VENDOR).exists():
        t.fail("%s: already present" % GUI_VENDOR)
    t.install(GUI_VENDOR, vendor, 0o644)
    t.install(GUI, t.source("gui.lua"), 0o644)
    t.install(GUI_TILES, t.source("gui_tiles.lua"), 0o644)


def patch_diag(t):
    t.replace(DIAG_WIRELESS, DIAG_SCAN, "")
    t.replace(DIAG_WIRELESS, DIAG_SCAN_STEP, "")
    t.replace(DIAG_WIRELESS, "diag_wireless\ndiag_log\n", "diag_log\n")
    for iface in ("wlan00", "wlan10"):
        t.replace(DIAG_WIRELESS, DIAG_APLIST % iface, "")
    for token in ("scan", "aplist", "notify"):
        if token in t.text(DIAG_WIRELESS):
            t.fail("%s: %s is left" % (DIAG_WIRELESS, token))


def install_administration(t):
    vendor = t.bytecode(ADMIN, require=(b"localweb", b"maclist",
                                        b"cur_device", b"Specified Devices"))
    if t.path(ADMIN_VENDOR).exists():
        t.fail("%s: already present" % ADMIN_VENDOR)
    t.install(ADMIN_VENDOR, vendor, 0o644)
    t.install(ADMIN, t.source("administration.lua"), 0o644)


def install_blocking(t):
    t.vendor("usr/lib/lua/luci/dispatcher.lua", require=(b"luci.forbidden",))
    t.bytecode("usr/lib/lua/luci/forbidden.lua",
               require=(b"luci.forbidden", b"admin/system/terminal"))
    # The reset and restore routes stay blocked.
    forbidden = t.source("forbidden.lua", require=(
        b'\t"admin/system/preset",\n', b'\t"admin/system/firstboot",\n',
        b'\t"rpc/conf_restore",\n'))
    t.install("usr/lib/lua/luci/forbidden.lua", forbidden, 0o644)

    t.vendor("sbin/autoupgrade")
    t.install("sbin/autoupgrade", t.script("stubs/autoupgrade"), 0o755)


def install_reset_backup(t):
    """The vendor reset and configuration backup/restore stay; flashing
    stays refused."""
    # firstboot: the overlay reset plus the NVRAM working copies in /data,
    # which the vendor NVRAM code rebuilds at boot; nothing else.
    data = t.vendor("sbin/firstboot", require=(
        b"/sbin/jffs2reset -y\n", b"rm -f /data/.user_nvram.setting\n",
        b"rm -f /data/psi*\n", b"rm -f /data/.kernel_nvram.setting\n"))
    for token in (b"licenses", b"bootstate", b"ubi", b"mtd", b"rm -r"):
        if token in data:
            t.fail("sbin/firstboot: vendor file contains %r" % token)
    t.vendor("sbin/preset", require=(
        b"\trestore) preset_restore;;\n", b"\t\tfirstboot\n",
        b"sysupgrade -r /tmp/backup.tar.gz", b"preset_uci_defaults\n"))
    # The Backup / Restore page encrypts and checks the archive with these.
    t.require("sbin/jffs2reset", "usr/bin/crypt", "usr/bin/future")

    vendor = t.vendor("sbin/sysupgrade", require=(
        b"-b|--create-backup) export CONF_BACKUP=",
        b"-r|--restore-backup) export CONF_RESTORE=",
        b'do_save_conffiles "$CONF_BACKUP"',
        b'tar -C / -x${TAR_V}zf "$CONF_RESTORE"'))
    t.install(VENDOR_SYSUPGRADE, vendor, 0o755)
    t.install("sbin/sysupgrade", t.script("stubs/sysupgrade", forbid=(
        b"platform_check_image", b"do_stage2", b"ubus call system", b"mtd ",
        b"ubiupdatevol", b"-F", b"--force")), 0o755)


def main():
    t = Tree(__file__)
    patch_reload_on_error(t)
    patch_apply(t)
    install_gui(t)
    patch_diag(t)
    install_administration(t)
    install_blocking(t)
    install_reset_backup(t)
    t.commit()


if __name__ == "__main__":
    main()
