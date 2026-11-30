module("luci.forbidden", package.seeall)

-- Direct URLs for firmware update, the preset pages, the vendor JSON-RPC
-- tree, service control and the hidden or broken pages. Each entry blocks
-- itself and every path below it.
local blocked = {
	"admin/system/terminal",
	"admin/system/upgrade",
	"admin/system/preset",
	"admin/system/firstboot",
	"admin/system/autoupgrade",
	"admin/system/onlineupdate",
	"admin/system/ssh",
	"admin/system/sshctl",
	"admin/system/sshinfo",
	"admin/system/cloud_management",
	"admin/servicectl",
	-- rpc/auth is the pre-auth API login endpoint; the dispatcher does not
	-- consult this module before authentication, and the handler rejects
	-- requests without credentials.
	"rpc/app",
	"rpc/syslog",
	"rpc/conf_backup",
	"rpc/conf_restore",
	"rpc/vpn_export",
	"rpc/vpn_import",
	"rpc/upload_firmware",
	"rpc/diag_export",
	"admin/network/wan",
	"admin/network/vpn",
	"admin/network/mesh",
	-- Devices page actions: Internet blocking, VPN, domain filter, time
	-- restriction and the app's device JSON.
	"admin/network/devices/internet",
	"admin/network/devices/vpn",
	"admin/network/devices/dnsfilter",
	"admin/network/devices/restriction",
	"admin/network/devices/all_devs",
	"admin/network/mode",
	"admin/network/snmp",
	"admin/system/mulplex",
	"admin/system/operation_mode",
	-- Its save switches both radios and runs /sbin/wifi itself; the LED
	-- page is admin/system/leds.
	"admin/system/led_and_button",
	"admin/network/wireless/config/macfilter",
	"admin/network/poe_passthrough",
	"admin/network/ddns",
	"admin/network/pingcheck",
	"admin/network/upnp",
	"admin/system/cwmp",
	"admin/network/firewall",
	"admin/network/macfilter",
	"admin/network/ipfilter",
	"admin/network/dnsfilter",
	"admin/network/arpbind",
	"admin/network/iptv",
	"admin/network/vlan",
	"admin/network/port_config",
	"admin/network/mirroring",
	"admin/services/dhcp",
	"admin/network/lan/config",
	"admin/services/portal",
	"admin/network/wireless/wsc",
	"admin/services/qos",
	"admin/portal",
	-- The repeater join creates a station interface and raises the wan.
	"admin/network/wireless/wds",
	"admin/network/wireless/guest",
	"admin/network/wireless/config/mlo",
	"admin/network/wireless/config/mlo_apply",
	"admin/network/wireless/config/multi_ssid_mlo",
	"admin/network/wireless/config/multi_ssid_add_edit_mlo",
	"admin/network/wireless/config/action_mlo_disable_toggle",
	"admin/network/wireless/config/action_remove_mlo",
	-- The single-SSID and router layouts of the Wi-Fi page; this AP shows
	-- the multi-SSID page.
	"admin/network/wireless/config/simple",
	"admin/network/wireless/config/general",
	"admin/network/wireless/config/multissid",
	"admin/network/wireless/config/combine",
	"admin/network/wireless/config/uncombine",
	"admin/network/wireless/config/combo",
	"admin/system/workmode",
	-- The setup wizard and its step handler write the config on a GET.
	"admin/wizard",
	"admin/guide",
	"admin/parental_control",
	"admin/system/poe",
	"admin/system/sandbox",
	"admin/system/btnctrl",
	"admin/network/alg",
	"admin/network/dmz",
	"admin/network/dns",
	"admin/network/forwards",
	"admin/network/trigger",
	"admin/network/ttl",
	"admin/network/routes",
	"admin/network/remoteweb",
	"admin/network/hosts",
	"admin/network/ipv6",
	"admin/network/qos",
	"admin/network/hqos",
	"admin/network/mqos",
	"admin/network/dtu",
	"admin/network/topology",
	"admin/diag/wan",
	"admin/diag/mwan3",
	"admin/diag/mesh",
	"admin/diag/gcom"
}

-- Backup / Restore and Reset work on the settings on flash: on a RAM
-- overlay the vendor reset cannot clear them, and the restore waits for the
-- flash overlay without end.
local flash_only = {
	"admin/system/backup",
	"admin/system/reset"
}

local function below(request, p)
	return request == p or request:sub(1, #p + 1) == p .. "/"
end

function flash_overlay()
	local f = io.open("/proc/mounts")
	if not f then
		return false
	end
	for line in f:lines() do
		local mp, fstype = line:match("^%S+ (%S+) (%S+)")
		if mp == "/overlay" and fstype == "ubifs" then
			f:close()
			return true
		end
	end
	f:close()
	return false
end

function path(user, request)
	for _, p in ipairs(blocked) do
		if below(request, p) then
			return true
		end
	end
	for _, p in ipairs(flash_only) do
		if below(request, p) then
			return not flash_overlay()
		end
	end
	return false
end
