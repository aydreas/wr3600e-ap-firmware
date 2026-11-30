-- The vendor section lists (luci.gui_vendor) for this AP: the tiles, Setup
-- tabs, dashboard panels and Diagnosis steps without a backend here are
-- left out (their routes are blocked in luci.forbidden), the image's own
-- pages open from or join the vendor tiles (luci.gui_tiles), and the setup
-- wizard is never offered.

require "luci.gui_vendor"

local gui = package.loaded["luci.gui"]
if type(gui) ~= "table" then
	return {}
end

-- Per section: pages that need wan, cloud, mesh or router state, and the
-- removed features (WPS, captive portal, rate limit, firmware update).
local HIDE = {
	carousel = { topology = true, internet = true },
	status = { mesh = true },
	setup = { portal = true, autoupgrade = true },
	network = {
		poe_passthrough = true, nqos = true, ddns = true,
		pingcheck = true, upnp = true, dhcp = true
	},
	security = {
		firewall = true, macfilter = true, ipfilter = true, dnsfilter = true,
		arpbind = true, wsc = true
	},
	system = { cwmp = true },
	diag = { mesh = true }
}

-- Backup / Restore and Reset work on the settings on flash.
local FLASH_ONLY = { system = { backup = true, reset = true } }

local vendor_show_section = gui.show_section

function gui.show_section(user, section, ...)
	local hide = HIDE[section] or {}
	local flash_only = FLASH_ONLY[section]
	if flash_only and require("luci.forbidden").flash_overlay() then
		flash_only = nil
	end
	local tiles = {}
	for _, tile in ipairs(require("luci.gui_tiles")) do
		if tile.section == section then
			tiles[#tiles + 1] = tile
		end
	end

	local shown, used = {}, {}
	for _, item in ipairs(vendor_show_section(user, section, ...) or {}) do
		if not hide[item.id] and not (flash_only and flash_only[item.id]) then
			local copy = {}
			for k, v in pairs(item) do
				copy[k] = v
			end
			for _, tile in ipairs(tiles) do
				if tile.id == item.id then
					copy.url = tile.url
					used[tile] = true
				end
			end
			shown[#shown + 1] = copy
		end
	end
	for _, tile in ipairs(tiles) do
		if not used[tile] and tile.title then
			shown[#shown + 1] = {
				id = tile.id, title = tile.title, url = tile.url,
				icon = tile.icon or "", modal = "", para = ""
			}
		end
	end
	return shown
end

function gui.show_wizard()
	return {}
end

return gui
