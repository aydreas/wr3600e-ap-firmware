-- LAN status model for the AP image. The LAN page tab requests detail=1 and
-- gets the full local table; the dashboard tile requests the same route
-- without detail and gets the compact IP address/subnet panel with a More
-- Details link to admin/network/lan. Missing values are text, never a
-- placeholder address.

local http = require "luci.http"
local state = require "luci.lanstate".state()

local function or_text(value, fallback)
	if type(value) == "string" and value ~= "" then
		return value
	end
	return fallback
end

local function build_url(path)
	local url
	pcall(function()
		url = require("luci.dispatcher").build_url(path)
	end)
	return url or ("/cgi-bin/luci/" .. path)
end

local detail = false
local ok, value = pcall(http.formvalue, "detail")
detail = ok and value == "1"

if not detail then
	m = PanelPage("icon-lan", translate("LAN"))
	m.footer = translate("More Details")
	m.hyperlink = build_url("admin/network/lan")

	local ip_text = or_text(state.ipv4, translate("Not connected"))
	if state.live_vlan then
		ip_text = ip_text .. " (" .. translate("VLAN") .. " " ..
			state.live_vlan .. ")"
	end

	s = m:section(Table, {
		{ content = translate("IP Address"), data = ip_text },
		{ content = translate("Subnet Mask"),
		  data = or_text(state.netmask, translate("Unknown")) },
	})
	s.class = "text-success"
	s.icon = "fa-check"

	o = s:option(DummyValue, "content", translate("Status"))
	o = s:option(DummyValue, "data", translate("Enabled"))

	return m
end

local mode = state.live_mode or state.mode
local mode_text = mode == "static" and translate("Static") or
	translate("Automatic (DHCP)")

local mgmt_text = translate("Off")
if state.live_vlan then
	mgmt_text = translate("VLAN") .. " " .. state.live_vlan
end

m = SimplePage(translate("LAN status"))
m.nomodal = true

s = m:section(Table, {
	{ content = translate("Mode"), data = mode_text },
	{ content = translate("IP Address"),
	  data = or_text(state.ipv4, translate("Not connected")) },
	{ content = translate("Subnet Mask"),
	  data = or_text(state.netmask, translate("Unknown")) },
	{ content = translate("Default Gateway"),
	  data = or_text(state.gateway, translate("None")) },
	{ content = translate("DNS Server"),
	  data = or_text(state.dns, translate("None")) },
	{ content = translate("Management VLAN"), data = mgmt_text },
})
s.class = "text-success"
s.icon = "fa-check"

o = s:option(DummyValue, "content", translate("Setting"))
o = s:option(DummyValue, "data", translate("Value"))

return m
